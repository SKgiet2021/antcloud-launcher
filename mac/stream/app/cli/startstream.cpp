// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#include "startstream.h"
#include "backend/computermanager.h"
#include "backend/computerseeker.h"
#include "backend/nightmodemanager.h"
#include "backend/ipcmanager.h"

#include <QJsonObject>
#include "streaming/session.h"

#include <QCoreApplication>
#include <QTimer>

#define COMPUTER_SEEK_TIMEOUT 30000
#define APP_SEEK_TIMEOUT 10000
#define PAIRING_TIMEOUT 60000

namespace CliStartStream
{

// Set by StreamCommandLineParser before main.cpp constructs the launcher.
// Auto-pairing is enabled by default to match the vendor client, but it only
// takes effect when a PIN was supplied with --pin.
static QString s_Pin;
static bool s_AutoPair = true;
static bool s_Night = false;
static bool s_NightTest = false;

void setPairingOptions(const QString &pin, bool autoPair, bool nightMode, bool nightTest)
{
    s_Pin = pin;
    s_AutoPair = autoPair;
    s_Night = nightMode;
    s_NightTest = nightTest;
}

bool isNightModeEnabled()
{
    return s_Night;
}

bool isNightModeTestEnabled()
{
    return s_NightTest;
}

enum State {
    StateInit,
    StateSeekComputer,
    StatePairing,
    StateSeekApp,
    StateStartSession,
    StateFailure,
};

class Event
{
public:
    enum Type {
        AppQuitCompleted,
        AppQuitRequested,
        ComputerFound,
        ComputerUpdated,
        Executed,
        PairingCompleted,
        Timedout,
    };

    Event(Type type)
        : type(type), computerManager(nullptr), computer(nullptr) {}

    Type type;
    ComputerManager *computerManager;
    NvComputer *computer;
    QString errorMessage;
};

class LauncherPrivate
{
    Q_DECLARE_PUBLIC(Launcher)

public:
    LauncherPrivate(Launcher *q) : q_ptr(q) {}

    void handleEvent(Event event)
    {
        Q_Q(Launcher);
        Session* session;
        NvApp app;

        switch (event.type) {
        // Occurs when CliStartStreamSegue becomes visible and the UI calls launcher's execute()
        case Event::Executed:
            if (m_State == StateInit) {
                m_State = StateSeekComputer;
                m_ComputerManager = event.computerManager;

                m_ComputerSeeker = new ComputerSeeker(m_ComputerManager, m_ComputerName, q);
                q->connect(m_ComputerSeeker, &ComputerSeeker::computerFound,
                           q, &Launcher::onComputerFound);
                q->connect(m_ComputerSeeker, &ComputerSeeker::errorTimeout,
                           q, &Launcher::onTimeout);
                m_ComputerSeeker->start(COMPUTER_SEEK_TIMEOUT);

                q->connect(m_ComputerManager, &ComputerManager::computerStateChanged,
                           q, &Launcher::onComputerUpdated);
                q->connect(m_ComputerManager, &ComputerManager::quitAppCompleted,
                           q, &Launcher::onQuitAppCompleted);
                q->connect(m_ComputerManager, &ComputerManager::pairingCompleted,
                           q, &Launcher::onPairingCompleted);

                IpcManager::notifyState(QStringLiteral("seeking-computer"));
                emit q->searchingComputer();
            }
            break;
        // Occurs when searched computer is found
        case Event::ComputerFound:
            if (m_State == StateSeekComputer) {
                m_Computer = event.computer;
                if (event.computer->pairState == NvComputer::PS_PAIRED) {
                    IpcManager::notifyState(QStringLiteral("already-paired"),
                                            QJsonObject{{QStringLiteral("computer"), event.computer->name}});
                    m_State = StateSeekApp;
                    m_TimeoutTimer->start(APP_SEEK_TIMEOUT);
                    emit q->searchingApp();
                } else if (m_AutoPair && !m_Pin.isEmpty()) {
                    // Pair with the supplied PIN before streaming. Polling was
                    // stopped by ComputerSeeker, so it is restarted after the
                    // pairing completes to fetch the newly available app list.
                    m_State = StatePairing;
                    m_TimeoutTimer->start(PAIRING_TIMEOUT);
                    IpcManager::notifyState(QStringLiteral("pairing-started"),
                                            QJsonObject{{QStringLiteral("computer"), event.computer->name}});
                    qInfo() << "Pairing with" << m_ComputerName << "before streaming";
                    m_ComputerManager->pairHost(event.computer, m_Pin);
                } else {
                    m_State = StateFailure;
                    QString msg = QObject::tr("Computer %1 has not been paired. "
                                              "Please open Antcloud to pair before streaming, or pass a PIN with --pin on the command line.")
                            .arg(event.computer->name);
                    IpcManager::notifyState(QStringLiteral("failure"),
                                            QJsonObject{{QStringLiteral("message"), msg}});
                    emit q->failed(msg);
                }
            }
            break;
        // Occurs when a computer is updated
        case Event::ComputerUpdated:
            if (m_State == StateSeekApp) {
                int index = getAppIndex();
                if (-1 != index) {
                    app = m_Computer->appList[index];
                    m_TimeoutTimer->stop();
                    if (isNotStreaming() || isStreamingApp(app)) {
                        m_State = StateStartSession;
                        stopPollingForApps();
                        m_FailureRetries = 0;
                        session = new Session(m_Computer, app, m_Preferences);
                        if (s_Night) {
                            m_NightModeManager = new NightModeManager(session, s_NightTest, q);
                        }
                        emit q->sessionCreated(app.name, session);
                    } else {
                        emit q->appQuitRequired(getCurrentAppName());
                    }
                }
            }
            break;
        // Occurs when pairing with the host completes
        case Event::PairingCompleted:
            if (m_State == StatePairing && event.computer == m_Computer) {
                m_TimeoutTimer->stop();
                if (event.errorMessage.isEmpty()) {
                    qInfo() << "Pairing completed with" << m_ComputerName;
                    m_FailureRetries = 0;
                    IpcManager::notifyState(QStringLiteral("pairing-succeeded"));
                    // Resume polling so the computer's new pair state is picked
                    // up and its app list is fetched before we look for the app.
                    m_State = StateSeekApp;
                    m_TimeoutTimer->start(APP_SEEK_TIMEOUT);
                    m_PollingForApps = true;
                    m_ComputerManager->startPolling();
                    emit q->searchingApp();
                } else {
                    qWarning() << "Pairing failed with" << m_ComputerName << ":" << event.errorMessage;
                    m_State = StateFailure;
                    IpcManager::notifyState(QStringLiteral("failure"),
                                            QJsonObject{{QStringLiteral("message"),
                                                         QObject::tr("Pairing failed: %1").arg(event.errorMessage)}});
                    emit q->failed(event.errorMessage);
                    retryOrQuit(event.errorMessage);
                }
            }
            break;
        // Occurs when there was another app running on computer and user accepted quit
        // confirmation dialog
        case Event::AppQuitRequested:
            if (m_State == StateSeekApp) {
                m_ComputerManager->quitRunningApp(m_Computer);
            }
            break;
        // Occurs when the previous app quit has been completed, handles quitting errors if any
        // happened. ComputerUpdated event's handler handles session start when previous app has
        // quit.
        case Event::AppQuitCompleted:
            if (m_State == StateSeekApp && !event.errorMessage.isEmpty()) {
                m_State = StateFailure;
                emit q->failed(QObject::tr("Quitting app failed, reason: %1").arg(event.errorMessage));
                retryOrQuit(event.errorMessage);
            }
            break;
        // Occurs when computer, pairing, or app search timed out
        case Event::Timedout:
            if (m_State == StateSeekComputer) {
                m_State = StateFailure;
                // Keep the user in the client instead of dropping them back to
                // the launcher. The UI clears this error and shows a retry
                // spinner two seconds later.
                IpcManager::notifyState(QStringLiteral("failure"),
                                        QJsonObject{{QStringLiteral("message"),
                                                     QObject::tr("Failed to connect to Virtual PC")}});
                emit q->failed(QObject::tr("Failed to connect to Virtual PC"));
                retryOrQuit(QObject::tr("Failed to connect to Virtual PC"));
            }
            if (m_State == StatePairing) {
                m_State = StateFailure;
                const QString message = QObject::tr("Pairing with %1 timed out").arg(m_ComputerName);
                IpcManager::notifyState(QStringLiteral("failure"),
                                        QJsonObject{{QStringLiteral("message"), message}});
                emit q->failed(message);
                retryOrQuit(message);
            }
            if (m_State == StateSeekApp) {
                m_State = StateFailure;
                const QString message = QObject::tr("Failed to find application %1").arg(m_AppName);
                IpcManager::notifyState(QStringLiteral("failure"),
                                        QJsonObject{{QStringLiteral("message"), message}});
                emit q->failed(message);
                retryOrQuit(message);
            }
            break;
        }
    }

    // Balances the startPolling() made after pairing.
    void stopPollingForApps()
    {
        if (m_PollingForApps) {
            m_PollingForApps = false;
            m_ComputerManager->stopPollingAsync();
        }
    }

    void retryOrQuit(const QString& message)
    {
        stopPollingForApps();
        if (m_FailureRetries < 2) {
            m_FailureRetries++;
            qInfo() << "Retrying the client flow after" << message
                    << "attempt" << m_FailureRetries;
            m_RetryTimer->start(2000);
            return;
        }

        qCritical() << "Giving up after" << m_FailureRetries + 1
                    << "attempts:" << message;
        // Leave the error visible briefly, then exit so the launcher is not
        // left polling a client that will never connect.
        QTimer::singleShot(5000, qApp, &QCoreApplication::quit);
    }

    int getAppIndex() const
    {
        for (int i = 0; i < m_Computer->appList.length(); i++) {
            if (m_Computer->appList[i].name.toLower() == m_AppName.toLower()) {
                return i;
            }
        }
        return -1;
    }

    bool isNotStreaming() const
    {
        return m_Computer->currentGameId == 0;
    }

    bool isStreamingApp(NvApp app) const
    {
        return m_Computer->currentGameId == app.id;
    }

    QString getCurrentAppName() const
    {
        for (const NvApp& app : m_Computer->appList) {
            if (m_Computer->currentGameId == app.id) {
                return app.name;
            }
        }
        return "<UNKNOWN>";
    }

    Launcher *q_ptr;
    QString m_ComputerName;
    QString m_AppName;
    QString m_Pin;
    bool m_AutoPair;
    StreamingPreferences *m_Preferences;
    ComputerManager *m_ComputerManager;
    ComputerSeeker *m_ComputerSeeker;
    NvComputer *m_Computer;
    State m_State;
    int m_FailureRetries = 0;
    bool m_PollingForApps = false;
    QTimer *m_TimeoutTimer;
    QTimer *m_RetryTimer;
    NightModeManager *m_NightModeManager = nullptr;
};

Launcher::Launcher(QString computer, QString app,
                   StreamingPreferences* preferences, QObject *parent)
    : QObject(parent),
      m_DPtr(new LauncherPrivate(this))
{
    Q_D(Launcher);
    d->m_ComputerName = computer;
    d->m_AppName = app;
    d->m_Pin = s_Pin;
    d->m_AutoPair = s_AutoPair;
    d->m_Preferences = preferences;
    // The stream command names the host directly, so no mDNS search is needed.
    d->m_Preferences->enableMdns = false;
    d->m_State = StateInit;
    d->m_TimeoutTimer = new QTimer(this);
    d->m_TimeoutTimer->setSingleShot(true);
    connect(d->m_TimeoutTimer, &QTimer::timeout,
            this, &Launcher::onTimeout);

    d->m_RetryTimer = new QTimer(this);
    d->m_RetryTimer->setSingleShot(true);
    connect(d->m_RetryTimer, &QTimer::timeout,
            this, &Launcher::onRetry);
}

Launcher::~Launcher()
{
}

void Launcher::execute(ComputerManager *manager)
{
    Q_D(Launcher);
    Event event(Event::Executed);
    event.computerManager = manager;
    d->handleEvent(event);
}

void Launcher::quitRunningApp()
{
    Q_D(Launcher);
    Event event(Event::AppQuitRequested);
    d->handleEvent(event);
}

bool Launcher::isExecuted() const
{
    Q_D(const Launcher);
    return d->m_State != StateInit;
}

void Launcher::onComputerFound(NvComputer *computer)
{
    Q_D(Launcher);
    Event event(Event::ComputerFound);
    event.computer = computer;
    d->handleEvent(event);
}

void Launcher::onComputerUpdated(NvComputer *computer)
{
    Q_D(Launcher);
    Event event(Event::ComputerUpdated);
    event.computer = computer;
    d->handleEvent(event);
}

void Launcher::onTimeout()
{
    Q_D(Launcher);
    Event event(Event::Timedout);
    d->handleEvent(event);
}

void Launcher::onQuitAppCompleted(QVariant error)
{
    Q_D(Launcher);
    Event event(Event::AppQuitCompleted);
    event.errorMessage = error.toString();
    d->handleEvent(event);
}

void Launcher::onPairingCompleted(NvComputer *computer, QString error)
{
    Q_D(Launcher);
    Event event(Event::PairingCompleted);
    event.computer = computer;
    event.errorMessage = error;
    d->handleEvent(event);
}

void Launcher::onRetry()
{
    Q_D(Launcher);
    if (d->m_State != StateFailure) {
        return;
    }

    d->m_State = StateSeekComputer;
    emit clearError();
    d->m_ComputerSeeker->start(COMPUTER_SEEK_TIMEOUT);
}

}
