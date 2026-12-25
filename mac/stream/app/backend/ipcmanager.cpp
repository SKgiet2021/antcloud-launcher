#include "ipcmanager.h"
#include "streaming/session.h"
#ifdef Q_OS_DARWIN
#include "streaming/macrecorder.h"
#endif

#include <QCoreApplication>
#include <QJsonDocument>
#include <QLocalServer>
#include <QLocalSocket>
#include <QtDebug>

#ifdef Q_OS_DARWIN
#include <cerrno>
#include <csignal>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#endif

static IpcManager* s_Instance = nullptr;

IpcManager::IpcManager(QObject* parent)
    : QObject(parent),
      m_Server(new QLocalServer(this))
{
    s_Instance = this;
    connect(m_Server, &QLocalServer::newConnection, this, &IpcManager::onNewConnection);

#ifdef Q_OS_DARWIN
    // Reports arrive on the recorder's thread. The sockets belong to this one.
    MacRecorder::setReporter([](const QJsonObject& message) {
        if (message.value(QStringLiteral("type")).toString() == QLatin1String("recording")) {
            Session::recheckDecoding();
        }
        if (s_Instance != nullptr) {
            QMetaObject::invokeMethod(s_Instance, [message]() {
                if (s_Instance != nullptr) {
                    s_Instance->broadcast(message);
                }
            }, Qt::QueuedConnection);
        }
    });
#endif
}

IpcManager::~IpcManager()
{
#ifdef Q_OS_DARWIN
    MacRecorder::setReporter(nullptr);
#endif
    if (s_Instance == this) {
        s_Instance = nullptr;
    }
    m_Server->close();
}

IpcManager* IpcManager::instance()
{
    return s_Instance;
}

void IpcManager::start()
{
    // One pipe per process: Windows lets several processes share a pipe name,
    // and a command meant for the second display could reach the main stream.
    const QString name = QStringLiteral("antcloud-ipc-%1").arg(QCoreApplication::applicationPid());
#ifndef Q_OS_WIN32
    // The name is a file here, and a stream that crashed leaves it behind. The
    // process number in it is ours now, so nobody else can be using it.
    QLocalServer::removeServer(name);
#endif
#ifdef Q_OS_DARWIN
    // Answering a launcher that has hung up must not end this process. It
    // cannot be set on the socket: macOS refuses that once the other end is gone.
    std::signal(SIGPIPE, SIG_IGN);
#endif
    if (!m_Server->listen(name)) {
        qWarning() << "IpcManager: could not start local server on" << name << ":"
                   << m_Server->errorString();
        return;
    }

    qInfo().noquote() << QStringLiteral("IpcManager: listening on '%1' (PID %2)")
                         .arg(m_Server->serverName())
                         .arg(QCoreApplication::applicationPid());
}

void IpcManager::onNewConnection()
{
    while (QLocalSocket* client = m_Server->nextPendingConnection()) {
#ifdef Q_OS_DARWIN
        // Only the process that started us may use this socket.
        const int fd = (int)client->socketDescriptor();
        pid_t peerPid = -1;
        socklen_t peerPidSize = sizeof(peerPid);
        bool envOk = false;
        const int envPid = qEnvironmentVariableIntValue("ANTCLOUD_PARENT_PID", &envOk);
        const pid_t allowedPid = (envOk && envPid > 0) ? static_cast<pid_t>(envPid) : getppid();
        if (fd < 0 || getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPid, &peerPidSize) != 0 ||
                peerPid != allowedPid) {
            qWarning() << "IpcManager: refused connection from PID" << peerPid;
            client->abort();
            client->deleteLater();
            continue;
        }
#endif
        m_Buffers.insert(client, QByteArray());
        connect(client, &QLocalSocket::readyRead, this, &IpcManager::onClientData);
        connect(client, &QLocalSocket::disconnected, this, &IpcManager::onClientDisconnected);

        // The launcher may have sent its command and hung up already. Writing to
        // such a socket closes it and loses the command, so read first.
        if (client->waitForReadyRead(0)) {
            readCommands(client);
        }

        QJsonObject hello;
        hello.insert(QStringLiteral("type"), QStringLiteral("hello"));
        hello.insert(QStringLiteral("pid"), QCoreApplication::applicationPid());
        hello.insert(QStringLiteral("role"), QStringLiteral("stream"));
        send(hello, client);
    }
}

void IpcManager::onClientData()
{
    if (auto* client = qobject_cast<QLocalSocket*>(sender())) {
        readCommands(client);
    }
}

void IpcManager::readCommands(QLocalSocket* client)
{
    if (!m_Buffers.contains(client)) {
        return;
    }

    // Taken out before any is carried out: answering one can end the connection,
    // and its buffer with it.
    QByteArray& buffer = m_Buffers[client];
    buffer.append(client->readAll());
    QList<QByteArray> lines = buffer.split('\n');
    buffer = lines.takeLast();
    // Accept a complete JSON document without a trailing newline. A brace alone
    // does not make it complete: text to be typed may contain braces, and it
    // arrives in pieces when it is long.
    if (buffer.trimmed().endsWith('}') && !QJsonDocument::fromJson(buffer).isNull()) {
        lines.append(buffer);
        buffer.clear();
    }

    for (const QByteArray& raw : std::as_const(lines)) {
        const QByteArray line = raw.trimmed();
        if (line.isEmpty()) {
            continue;
        }

        QJsonParseError error;
        const QJsonDocument document = QJsonDocument::fromJson(line, &error);
        if (error.error != QJsonParseError::NoError || !document.isObject()) {
            // Not the line itself: it may hold text the user is sending.
            qWarning().noquote() << QStringLiteral("IpcManager: received invalid JSON from client (%1 bytes): %2")
                                    .arg(line.size()).arg(error.errorString());
            continue;
        }

        const QJsonObject object = document.object();
        const QString command = object.value(QStringLiteral("cmd")).toString();
        if (command == QLatin1String("quit")) {
            qInfo() << "IpcManager: external app requested quit";
            emit quitRequested();
        }
        else if (command == QLatin1String("keepalive")) {
            const bool enabled = object.value(QStringLiteral("enabled")).toBool(false);
            m_KeepAliveEnabled.store(enabled, std::memory_order_release);
            qInfo() << "IpcManager: keepalive" << enabled;
        }
#ifdef Q_OS_DARWIN
        else if (command == QLatin1String("visible")) {
            // Hides or shows the stream window without ending the session.
            const bool visible = object.value(QStringLiteral("visible")).toBool(false);
            qInfo() << "IpcManager: visible" << visible;
            Session::setStreamVisible(visible);
        }
        else if (command == QLatin1String("type")) {
            // The text itself is never logged.
            qInfo() << "IpcManager: type";
            Session::postText(object.value(QStringLiteral("text")).toString());
        }
        else if (handleRecording(command, object)) {
            qInfo().noquote() << "IpcManager:" << command;
        }
#endif
        else if (command == QLatin1String("note")) {
            Session::postNote(object.value(QStringLiteral("text")).toString());
        }
        else if (command == QLatin1String("ping")) {
            QJsonObject pong;
            pong.insert(QStringLiteral("type"), QStringLiteral("pong"));
            send(pong, client);
        }
        else if (!command.isEmpty()) {
            qWarning().noquote() << QStringLiteral("IpcManager: unknown command '%1'").arg(command);
        }
    }
}

#ifdef Q_OS_DARWIN
bool IpcManager::handleRecording(const QString& command, const QJsonObject& object)
{
    if (command == QLatin1String("record.start")) {
        MacRecorder::Options options;
        options.path = object.value(QStringLiteral("path")).toString();
        options.fps = object.value(QStringLiteral("fps")).toInt(options.fps);
        options.bitrateKbps = object.value(QStringLiteral("bitrateKbps")).toInt(options.bitrateKbps);
        options.hardware = object.value(QStringLiteral("hardware")).toBool(options.hardware);
        options.systemAudio = object.value(QStringLiteral("systemAudio")).toBool(options.systemAudio);
        options.mic = object.value(QStringLiteral("mic")).toBool(options.mic);
        MacRecorder::start(options);
    }
    else if (command == QLatin1String("record.pause")) {
        MacRecorder::pause();
    }
    else if (command == QLatin1String("record.resume")) {
        MacRecorder::resume();
    }
    else if (command == QLatin1String("record.stop")) {
        MacRecorder::stop();
    }
    else if (command == QLatin1String("screenshot")) {
        MacRecorder::screenshot(object.value(QStringLiteral("id")).toString(),
                                object.value(QStringLiteral("path")).toString(),
                                object.value(QStringLiteral("format")).toString() == QLatin1String("JPEG"));
    }
    else {
        return false;
    }
    return true;
}
#endif

void IpcManager::onClientDisconnected()
{
    auto* client = qobject_cast<QLocalSocket*>(sender());
    if (client == nullptr) {
        return;
    }

    readCommands(client);
    m_Buffers.remove(client);
    client->deleteLater();
}

void IpcManager::send(const QJsonObject& object, QLocalSocket* client)
{
    if (client == nullptr || client->state() != QLocalSocket::ConnectedState) {
        return;
    }

    QByteArray line = QJsonDocument(object).toJson(QJsonDocument::Compact) + '\n';
#ifdef Q_OS_DARWIN
    // The launcher may have sent a command and hung up already. When Qt finds
    // that out by writing, it closes the socket and drops the command unread.
    // Written this way, only the answer is lost.
    if (client->bytesToWrite() == 0) {
        const int socket = (int)client->socketDescriptor();
        const ssize_t sent = ::send(socket, line.constData(), line.size(), MSG_DONTWAIT);
        if (sent < 0 && errno != EAGAIN && errno != ENOBUFS) {
            return;
        }
        if (sent > 0) {
            line.remove(0, sent);
        }
        if (line.isEmpty()) {
            return;
        }
    }
#endif
    client->write(line);
    client->flush();
}

void IpcManager::broadcast(const QJsonObject& object)
{
    for (auto* client : m_Buffers.keys()) {
        send(object, client);
    }
}

void IpcManager::notifyState(const QString& state, const QJsonObject& extra)
{
    if (s_Instance == nullptr) {
        return;
    }

    QJsonObject object = extra;
    object.insert(QStringLiteral("type"), QStringLiteral("state"));
    object.insert(QStringLiteral("state"), state);
    s_Instance->broadcast(object);
}
