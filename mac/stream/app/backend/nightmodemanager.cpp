#include "nightmodemanager.h"
#include "streaming/session.h"
#include "streaming/video/overlaymanager.h"

#include <QCoreApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QUrl>
#include <QtDebug>

#include <SDL.h>

namespace {
const QUrl kRealtimeUrl(QStringLiteral("https://api.antcloud.co/api/realtime"));
constexpr int kPollNormalMs = 5 * 60 * 1000;
constexpr int kPollNearEndMs = 60 * 1000;
// A failed sync never falls back to the local clock, so retry quickly instead
// of waiting a full poll interval for the next trusted sample.
constexpr int kPollRetryMs = 30 * 1000;
constexpr int kTestStepMs = 3000;
}

NightModeManager::NightModeManager(Session* session, bool testMode, QObject* parent)
    : QObject(parent),
      m_Session(session),
      m_Network(new QNetworkAccessManager(this)),
      m_PollTimer(new QTimer(this)),
      m_TestTimer(new QTimer(this)),
      m_DisconnectTimer(new QTimer(this)),
      m_HideTimer(new QTimer(this)),
      m_Started(false),
      m_TestMode(testMode),
      m_TestFinished(false),
      m_DisconnectScheduled(false),
      m_TestIndex(0),
      m_LastWarningMinutes(0)
{
    m_PollTimer->setSingleShot(true);
    m_TestTimer->setSingleShot(true);
    m_DisconnectTimer->setSingleShot(true);
    m_HideTimer->setSingleShot(true);

    // Match the mapping/compat fetchers: never downgrade the realtime call to
    // HTTP and do not follow unsafe redirects.
    m_Network->setStrictTransportSecurityEnabled(true);
    m_Network->setRedirectPolicy(QNetworkRequest::NoLessSafeRedirectPolicy);

    connect(m_PollTimer, &QTimer::timeout, this, &NightModeManager::onTimerTick);
    connect(m_TestTimer, &QTimer::timeout, this, &NightModeManager::showNextTestMessage);
    connect(m_DisconnectTimer, &QTimer::timeout, this, &NightModeManager::onDisconnectTimeout);
    connect(m_HideTimer, &QTimer::timeout, this, &NightModeManager::hideMessage);
    connect(m_Network, &QNetworkAccessManager::finished, this, &NightModeManager::onServerTimeReply);

    connect(session, &Session::connectionStarted, this, &NightModeManager::start);
    connect(session, &Session::sessionFinished, this, [this]() {
        m_PollTimer->stop();
        m_TestTimer->stop();
        m_DisconnectTimer->stop();
        m_HideTimer->stop();
    });
}

NightModeManager::~NightModeManager()
{
    m_PollTimer->stop();
    m_TestTimer->stop();
    m_DisconnectTimer->stop();
    m_HideTimer->stop();
}

void NightModeManager::start()
{
    if (m_Started) {
        return;
    }
    m_Started = true;

    if (m_TestMode) {
        qInfo() << "Night Mode: Starting TEST MODE - will show all messages";
        m_TestIndex = 0;
        showNextTestMessage();
        return;
    }

    // The vendor client renders this through the status overlay at stream start.
    showMessage(QStringLiteral("Night mode enabled - Session until 9:35 AM"));
    fetchServerTime();
    m_PollTimer->start(kPollNormalMs);
}

void NightModeManager::hideMessage()
{
    if (m_Session != nullptr) {
        m_Session->getOverlayManager().setOverlayState(Overlay::OverlayStatusUpdate, false);
    }
}

void NightModeManager::showMessage(const QString& message)
{
    if (m_Session == nullptr) {
        return;
    }

    QByteArray text = message.toUtf8();
    m_Session->getOverlayManager().updateOverlayText(Overlay::OverlayStatusUpdate, text.constData());
    m_Session->getOverlayManager().setOverlayState(Overlay::OverlayStatusUpdate, true);

    // The test mode replaces and clears its messages itself.
    if (!m_TestMode) {
        m_HideTimer->start(10000);
    }
}

void NightModeManager::fetchServerTime()
{
    QNetworkRequest request(kRealtimeUrl);
    request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("Antcloud/6.1.0"));
    m_Network->get(request);
}

void NightModeManager::onServerTimeReply(QNetworkReply* reply)
{
    if (reply == nullptr) {
        return;
    }
    reply->deleteLater();

    if (!m_Started) {
        return;
    }

    if (reply->error() != QNetworkReply::NoError) {
        // The local clock is not trusted: a skewed PC inside the 09:35-09:40
        // band would arm a disconnect that no later sync ever cancels. Keep
        // whatever schedule was derived from real server time and retry.
        qWarning() << "Night Mode: Network error fetching time:" << reply->errorString();
        qWarning() << "- deferring the night check (local clock is not used)";
        m_PollTimer->start(kPollRetryMs);
        return;
    }

    const QJsonDocument document = QJsonDocument::fromJson(reply->readAll());
    const QString timeString = document.object().value(QStringLiteral("time")).toString();
    QDateTime serverTime = QDateTime::fromString(timeString, Qt::ISODate);
    if (!serverTime.isValid()) {
        qWarning() << "Night Mode: Network error fetching time: invalid server time";
        qWarning() << "- deferring the night check (local clock is not used)";
        m_PollTimer->start(kPollRetryMs);
        return;
    }

    m_LocalTimeAtSync = QDateTime::currentDateTime();
    m_ServerTimeAtSync = serverTime;
    updateFromServerTime(serverTime);
}

QDateTime NightModeManager::currentServerTime() const
{
    // No trusted anchor yet: return an invalid value so callers defer instead
    // of silently treating the local clock as server time.
    if (!m_ServerTimeAtSync.isValid() || !m_LocalTimeAtSync.isValid()) {
        return QDateTime();
    }

    return m_ServerTimeAtSync.addSecs(m_LocalTimeAtSync.secsTo(QDateTime::currentDateTime()));
}

void NightModeManager::updateFromServerTime(const QDateTime& serverTime)
{
    Q_UNUSED(serverTime)

    const QDateTime now = currentServerTime();
    const ClockEvaluation evaluation = evaluateNightClock(now);
    if (!evaluation.valid) {
        qWarning() << "Night Mode: no trusted server time yet; deferring the night check";
        m_PollTimer->start(kPollRetryMs);
        return;
    }

    if (evaluation.withinGrace) {
        if (!m_DisconnectScheduled) {
            m_DisconnectScheduled = true;
            showMessage(QStringLiteral("Night time ended - you have %1 min left until disconnected")
                        .arg(qMax(1, (evaluation.secondsToDisconnect + 59) / 60)));
        }

        // Always re-arm against the absolute rollover instant. A sync that
        // lands late in the window shortens the timer, and a clock correction
        // cannot leave a stale 5 minute delay running.
        m_DisconnectTimer->start(qMax(1, evaluation.secondsToDisconnect) * 1000);
        m_PollTimer->start(kPollNearEndMs);
        return;
    }

    if (m_DisconnectScheduled) {
        // Server time is before the cut-off again (or has moved back past it).
        // The armed disconnect was based on stale data: cancel it instead of
        // killing a session that is still inside the night window.
        m_DisconnectScheduled = false;
        m_DisconnectTimer->stop();
        m_LastWarningMinutes = 0;
        qInfo() << "Night Mode: server time is before the cut-off; armed disconnect cancelled";
    }

    const int minutesLeft = evaluation.minutesLeft;
    if (minutesLeft <= 15) {
        const int warningThreshold = nextWarningThreshold(minutesLeft, m_LastWarningMinutes);
        if (warningThreshold != 0) {
            m_LastWarningMinutes = warningThreshold;
            showMessage(QStringLiteral("Night time ending - You have %1 min left until disconnected")
                        .arg(minutesLeft));
        }
        m_PollTimer->start(kPollNearEndMs);
    }
    else {
        m_PollTimer->start(kPollNormalMs);
    }
}

void NightModeManager::onTimerTick()
{
    if (!m_Started || m_TestMode) {
        return;
    }
    fetchServerTime();
}

void NightModeManager::onDisconnectTimeout()
{
    SDL_LogInfo(SDL_LOG_CATEGORY_APPLICATION,
                "Night mode session ended - disconnecting");

    SDL_Event event = {};
    event.type = SDL_QUIT;
    event.quit.timestamp = SDL_GetTicks();
    SDL_PushEvent(&event);
}

void NightModeManager::showNextTestMessage()
{
    if (!m_TestMode) {
        return;
    }

    static const char* messages[] = {
        "Night time ending - You have 15 min left until disconnected",
        "Night time ending - You have 10 min left until disconnected",
        "Night time ending - You have 5 min left until disconnected",
        "Night time ended - you have 5 min left until disconnected",
    };

    const int count = static_cast<int>(sizeof(messages) / sizeof(messages[0]));
    if (m_TestIndex < count) {
        const QString message = QString::fromUtf8(messages[m_TestIndex]);
        qDebug() << "Night Mode TEST:" << message;
        showMessage(message);
        m_TestIndex++;
        m_TestTimer->start(kTestStepMs);
        return;
    }

    if (!m_TestFinished) {
        m_TestFinished = true;
        qDebug() << "Night Mode TEST MODE: All messages shown, finishing in 10s";
        m_TestTimer->start(kTestStepMs);
        return;
    }

    qDebug() << "Night Mode TEST MODE: Completed";
    m_TestTimer->stop();
    hideMessage();
}
