#pragma once

#include <QObject>
#include <QHash>
#include <QJsonObject>
#include <atomic>

class QLocalServer;
class QLocalSocket;

// Small compatibility server for the Antcloud desktop app. The vendor client
// exposes a named pipe called "antcloud-ipc" so the launcher can ask it to
// quit, show or hide its stream window, or report pairing state.
class IpcManager : public QObject
{
    Q_OBJECT

public:
    explicit IpcManager(QObject* parent = nullptr);
    ~IpcManager();

    void start();

    static IpcManager* instance();
    static void notifyState(const QString& state, const QJsonObject& extra = QJsonObject());

    // The launcher sets this from the Keep-alive checkbox. When enabled, the
    // quit shortcut hides this client instead of ending the stream.
    bool isKeepAliveEnabled() const { return m_KeepAliveEnabled.load(std::memory_order_acquire); }

signals:
    void quitRequested();

private slots:
    void onNewConnection();
    void onClientData();
    void readCommands(QLocalSocket* client);
    void onClientDisconnected();

private:
    void send(const QJsonObject& object, QLocalSocket* client);
    void broadcast(const QJsonObject& object);
#ifdef Q_OS_DARWIN
    bool handleRecording(const QString& command, const QJsonObject& object);
#endif

    QLocalServer* m_Server;
    QHash<QLocalSocket*, QByteArray> m_Buffers;
    std::atomic<bool> m_KeepAliveEnabled{false};
};
