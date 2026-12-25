// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#pragma once

#include <QObject>
#include <QString>
#include <QVariant>

class ComputerManager;
class NvComputer;
class Session;
class StreamingPreferences;

namespace CliStartStream
{

class Event;
class LauncherPrivate;

// Staged by StreamCommandLineParser before main.cpp constructs the launcher,
// since the stock launcher constructor does not receive the pairing options.
void setPairingOptions(const QString &pin, bool autoPair, bool nightMode, bool nightTest);
bool isNightModeEnabled();
bool isNightModeTestEnabled();

class Launcher : public QObject
{
    Q_OBJECT
    Q_DECLARE_PRIVATE_D(m_DPtr, Launcher)

public:
    explicit Launcher(QString computer, QString app,
                      StreamingPreferences* preferences,
                      QObject *parent = nullptr);
    ~Launcher();
    Q_INVOKABLE void execute(ComputerManager *manager);
    Q_INVOKABLE void quitRunningApp();
    Q_INVOKABLE bool isExecuted() const;

signals:
    void searchingComputer();
    void searchingApp();
    void sessionCreated(QString appName, Session *session);
    void failed(QString text);
    void appQuitRequired(QString appName);
    void clearError();

private slots:
    void onComputerFound(NvComputer *computer);
    void onComputerUpdated(NvComputer *computer);
    void onTimeout();
    void onQuitAppCompleted(QVariant error);
    void onPairingCompleted(NvComputer *computer, QString error);
    void onRetry();

private:
    QScopedPointer<LauncherPrivate> m_DPtr;
};

}
