#pragma once

#include <QObject>
#include <QDateTime>
#include <QTimeZone>
#include <QTimer>

class QNetworkAccessManager;
class QNetworkReply;
class Session;

// Mirrors the Antcloud client's night-session guard. The launcher passes
// --night when the account is on a Night Plan; this class keeps the remaining
// session time in sync with the server clock and warns before the window ends.
class NightModeManager : public QObject
{
    Q_OBJECT

public:
    explicit NightModeManager(Session* session, bool testMode, QObject* parent = nullptr);
    ~NightModeManager();

    void start();

    // Night-plan cut-off in server time, matching the launcher's
    // [NightPlan Monitor] boundary (09:35). A short grace period follows the
    // cut-off before the client force-disconnects the stream.
    static constexpr int NightCutoffSeconds = 9 * 3600 + 35 * 60;
    static constexpr int NightGraceSeconds = 5 * 60;
    static constexpr int NightRolloverSeconds = NightCutoffSeconds + NightGraceSeconds;

    // Pure helper (no session or network state) so the cut-off rules are
    // testable offline. Returns the next cut-off in server-time terms.
    static QDateTime nextNightCutoff(const QDateTime& now)
    {
        // Build midnight in the server's zone, not the local machine's zone:
        // the API timestamp may be UTC while the PC is in another time zone.
        QDateTime cutoff = now.date().startOfDay(now.timeZone()).addSecs(NightCutoffSeconds);

        // Roll over to tomorrow only once cut-off + grace has passed. Rolling
        // over at the cut-off (or at 09:30) would skip the final warning and
        // the disconnect window for sessions still running.
        if (now.time().msecsSinceStartOfDay() >= NightRolloverSeconds * 1000) {
            cutoff = cutoff.addDays(1);
        }

        return cutoff;
    }

    // Decision produced from one server-time sample. Pure, so the arm/cancel
    // rules can be verified offline (tests\nightmode).
    struct ClockEvaluation
    {
        // False when the caller has no trusted server time. The manager must
        // then defer the check instead of guessing from the local clock.
        bool valid;
        // True between the cut-off and cut-off + grace.
        bool withinGrace;
        // Seconds until the next cut-off; zero or negative inside the grace band.
        qint64 secondsLeft;
        // Seconds until the absolute rollover instant (cut-off + grace) while
        // inside the grace band, so a re-arm always targets the same moment.
        int secondsToDisconnect;
        // Whole minutes (rounded up) until the next cut-off, for the warnings.
        int minutesLeft;
    };

    static ClockEvaluation evaluateNightClock(const QDateTime& now)
    {
        ClockEvaluation result = {};
        if (!now.isValid()) {
            // No trusted server time: never arm from the local clock.
            return result;
        }

        result.valid = true;
        const QDateTime target = nextNightCutoff(now);
        result.secondsLeft = now.secsTo(target);
        result.minutesLeft = static_cast<int>(
            ((result.secondsLeft > 0 ? result.secondsLeft : 0) + 59) / 60);

        // Compare instants rather than the truncated second count so a sample
        // half a second before the cut-off does not count as "inside".
        if (now >= target) {
            result.withinGrace = true;
            const QDateTime rollover =
                now.date().startOfDay(now.timeZone()).addSecs(NightRolloverSeconds);
            result.secondsToDisconnect = static_cast<int>(qMax<qint64>(now.secsTo(rollover), 0));
        }

        return result;
    }

    // Returns the warning threshold to use for a server-time sample, or 0 when
    // no new warning is due. Thresholds are checked from tightest to loosest so
    // a late start shows only the tightest applicable warning. A zero
    // lastWarningMinutes is the initial/reset state; otherwise only thresholds
    // below the previously shown one remain.
    static int nextWarningThreshold(int minutesLeft, int lastWarningMinutes)
    {
        static const int thresholds[] = { 5, 10, 15 };
        for (int threshold : thresholds) {
            if (minutesLeft <= threshold &&
                (lastWarningMinutes == 0 || threshold < lastWarningMinutes)) {
                return threshold;
            }
        }
        return 0;
    }

private slots:
    void onTimerTick();
    void onServerTimeReply(QNetworkReply* reply);
    void onDisconnectTimeout();
    void hideMessage();
    void showNextTestMessage();

private:
    void showMessage(const QString& message);
    void fetchServerTime();
    void updateFromServerTime(const QDateTime& serverTime);
    QDateTime currentServerTime() const;

    Session* m_Session;
    QNetworkAccessManager* m_Network;
    QTimer* m_PollTimer;
    QTimer* m_TestTimer;
    QTimer* m_DisconnectTimer;
    QTimer* m_HideTimer;

    QDateTime m_LocalTimeAtSync;
    QDateTime m_ServerTimeAtSync;

    bool m_Started;
    bool m_TestMode;
    bool m_TestFinished;
    bool m_DisconnectScheduled;
    int m_TestIndex;
    int m_LastWarningMinutes;
};
