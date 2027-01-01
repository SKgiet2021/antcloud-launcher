#include "seconddisplaycli.h"

#include "backend/computermanager.h"
#include "backend/computerseeker.h"
#include "backend/identitymanager.h"
#include "cli/commandlineparser.h"
#include "cli/startstream.h"
#include "settings/streamingpreferences.h"
#include "streaming/session.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QThreadPool>
#include <QTimer>
#include <QtDebug>

#include <cstdio>
#include <cstdlib>

namespace {

const int kSeekTimeoutMs = 10000;
// The owner signs in on the PC and types the PIN there: a little less than the engine waits.
const int kPairTimeoutMs = 170000;
const int kQuitTimeoutMs = 35000;

void printLine(const QJsonObject& object)
{
    const QByteArray line = QJsonDocument(object).toJson(QJsonDocument::Compact);
    fwrite(line.constData(), 1, (size_t)line.size(), stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

[[noreturn]] void failQuiet(const QString& reason)
{
    QJsonObject result;
    result.insert(QStringLiteral("ok"), false);
    result.insert(QStringLiteral("reason"), reason);
    printLine(result);
    fflush(stderr);
    // Exit at once: a task still polling must not hold the command open.
    std::_Exit(1);
}

class QuietRunner : public QObject
{
public:
    explicit QuietRunner(const QString& action, const QString& host, const QString& pin)
        : m_Action(action), m_Host(host), m_Pin(pin)
    {
    }

    int run()
    {
        // Own settings store: these are the second display's identity and hosts.
        IdentityManager::get();
        StreamingPreferences* preferences = StreamingPreferences::get();
        // The host is named directly; no mDNS search is needed.
        preferences->enableMdns = false;
        m_Manager = new ComputerManager(preferences, m_Action == QLatin1String("list"));

        connect(m_Manager, &ComputerManager::computerAddCompleted,
                this, [this](QVariant success, QVariant) {
            if (!success.toBool() && m_State == Seeking) {
                fail(QStringLiteral("noHost"));
            }
        });
        connect(m_Manager, &ComputerManager::pairingFinished,
                this, [this](NvComputer*, QString, int result) {
            if (m_State != Pairing) {
                return;
            }
            switch (result) {
            case ComputerManager::PairSucceeded:
                finishSuccess();
                break;
            case ComputerManager::PairWrongPin:
                fail(QStringLiteral("wrongPin"));
                break;
            default:
                fail(QStringLiteral("other"));
                break;
            }
        });
        connect(m_Manager, &ComputerManager::quitAppCompleted,
                this, [this](QVariant error) {
            if (m_State != Quitting) {
                return;
            }
            if (error.toString().isEmpty()) {
                finishSuccess();
            }
            else {
                fail(QStringLiteral("other"));
            }
        });

        m_Timer = new QTimer(this);
        m_Timer->setSingleShot(true);
        connect(m_Timer, &QTimer::timeout, this, [this]() {
            fail(m_State == Seeking ? QStringLiteral("noHost") : QStringLiteral("other"));
        });

        m_Seeker = new ComputerSeeker(m_Manager, m_Host, this);
        connect(m_Seeker, &ComputerSeeker::computerFound, this, [this](NvComputer* computer) {
            onComputerFound(computer);
        });
        connect(m_Seeker, &ComputerSeeker::errorTimeout, this, [this]() {
            fail(QStringLiteral("noHost"));
        });

        m_State = Seeking;
        m_Timer->start(kSeekTimeoutMs);
        m_Seeker->start(kSeekTimeoutMs);

        m_Loop.exec();

        // Let the host save finish before the process is gone. On a timeout a
        // request may still be running; leave the manager alone then.
        const bool drained = QThreadPool::globalInstance()->waitForDone(m_ExitCode == 0 ? 3000 : 500);
        if (drained) {
            delete m_Manager;
            m_Manager = nullptr;
        }
        return m_ExitCode;
    }

private:
    enum State {
        Idle,
        Seeking,
        Pairing,
        Quitting,
    };

    void onComputerFound(NvComputer* computer)
    {
        if (m_State != Seeking) {
            return;
        }

        if (m_Action == QLatin1String("pair")) {
            if (computer->pairState == NvComputer::PS_PAIRED) {
                finishSuccess();
                return;
            }
            m_State = Pairing;
            m_Timer->start(kPairTimeoutMs);
            m_Manager->pairHost(computer, m_Pin);
            return;
        }

        if (computer->pairState != NvComputer::PS_PAIRED) {
            fail(QStringLiteral("notPaired"));
            return;
        }

        if (m_Action == QLatin1String("list")) {
            finishList(computer);
            return;
        }

        if (m_Action == QLatin1String("quit")) {
            m_State = Quitting;
            m_Timer->start(kQuitTimeoutMs);
            m_Manager->quitRunningApp(computer);
            return;
        }

        fail(QStringLiteral("other"));
    }

    void finishList(NvComputer* computer)
    {
        QJsonArray apps;
        for (const NvApp& app : computer->appList) {
            apps.append(app.name);
        }
        QJsonObject result;
        result.insert(QStringLiteral("ok"), true);
        result.insert(QStringLiteral("apps"), apps);
        printLine(result);
        fflush(stderr);
        finish(0);
    }

    void finishSuccess()
    {
        printLine(QJsonObject{{QStringLiteral("ok"), true}});
        fflush(stderr);
        finish(0);
    }

    void fail(const QString& reason)
    {
        QJsonObject result;
        result.insert(QStringLiteral("ok"), false);
        result.insert(QStringLiteral("reason"), reason);
        printLine(result);
        fflush(stderr);
        finish(1);
    }

    void finish(int exitCode)
    {
        m_ExitCode = exitCode;
        m_State = Idle;
        if (m_Timer != nullptr) {
            m_Timer->stop();
        }
        m_Loop.quit();
    }

    QString m_Action;
    QString m_Host;
    QString m_Pin;
    ComputerManager* m_Manager = nullptr;
    ComputerSeeker* m_Seeker = nullptr;
    QTimer* m_Timer = nullptr;
    QEventLoop m_Loop;
    State m_State = Idle;
    int m_ExitCode = 1;
};

class SecondStreamDriver : public QObject
{
public:
    SecondStreamDriver(ComputerManager* manager, CliStartStream::Launcher* launcher)
        : m_Manager(manager), m_Launcher(launcher)
    {
    }

    void start()
    {
        connect(m_Launcher, &CliStartStream::Launcher::failed, this, [](const QString& message) {
            qWarning().noquote() << message;
            // No window will come: end, so that the engine can say so.
            QCoreApplication::exit(1);
        });
        connect(m_Launcher, &CliStartStream::Launcher::appQuitRequired, this, [](const QString& appName) {
            qWarning().noquote() << QStringLiteral("Another app is running on the PC: %1").arg(appName);
            QCoreApplication::exit(1);
        });
        connect(m_Launcher, &CliStartStream::Launcher::sessionCreated, this,
                [this](const QString&, Session* session) {
            if (m_Session != nullptr) {
                return;
            }
            m_Session = session;
            connect(session, &Session::displayLaunchError, this, [](const QString& text) {
                qWarning().noquote() << text;
            });
            connect(session, &Session::readyForDeletion, this, [session]() {
                session->deleteLater();
                QCoreApplication::quit();
            });
            QTimer::singleShot(0, this, [session]() {
                session->exec(nullptr);
            });
        });
        m_Launcher->execute(m_Manager);
    }

private:
    ComputerManager* m_Manager;
    CliStartStream::Launcher* m_Launcher;
    Session* m_Session = nullptr;
};

} // namespace

int SecondDisplayCli::runQuiet(const QString& action, const QStringList& args)
{
    QStringList positional;
    QString pin;
    for (int i = 1; i < args.size(); i++) {
        const QString& arg = args.at(i);
        if (arg == QLatin1String("--second-display") || arg == QLatin1String("--csv") ||
                arg == QLatin1String("--verbose")) {
            continue;
        }
        if (arg == QLatin1String("--pin")) {
            if (i + 1 < args.size()) {
                pin = args.at(++i);
            }
            continue;
        }
        if (arg.startsWith(QLatin1String("--pin="))) {
            pin = arg.mid(6);
            continue;
        }
        if (arg.startsWith(QLatin1Char('-'))) {
            continue;
        }
        positional.append(arg);
    }

    const QString host = positional.value(1);
    if (host.isEmpty()) {
        failQuiet(QStringLiteral("other"));
    }
    if (action == QLatin1String("pair")) {
        if (pin.length() != 4) {
            failQuiet(QStringLiteral("other"));
        }
        for (const QChar& c : pin) {
            if (c < QLatin1Char('0') || c > QLatin1Char('9')) {
                failQuiet(QStringLiteral("other"));
            }
        }
    }

    QuietRunner runner(action, host, pin);
    return runner.run();
}

int SecondDisplayCli::runStream(const QStringList& args)
{
    StreamingPreferences* preferences = StreamingPreferences::get();
    StreamCommandLineParser parser;
    parser.parse(args, preferences);

    IdentityManager::get();

    ComputerManager* manager = new ComputerManager(preferences, true);
    QObject::connect(manager, &ComputerManager::computerAddCompleted, manager,
                     [](QVariant success, QVariant) {
        if (!success.toBool()) {
            QCoreApplication::exit(1);
        }
    });
    auto* launcher = new CliStartStream::Launcher(parser.getHost(), parser.getAppName(),
                                                  preferences, QCoreApplication::instance());
    SecondStreamDriver driver(manager, launcher);
    driver.start();

    const int result = QCoreApplication::exec();

    if (QThreadPool::globalInstance()->waitForDone(2500)) {
        delete launcher;
        delete manager;
        return result;
    }
    // The stream did not finish in time; do not wait for its workers.
    std::_Exit(result);
}
