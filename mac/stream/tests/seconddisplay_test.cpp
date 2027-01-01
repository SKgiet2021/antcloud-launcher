// Link with the stream app objects in place of main.cpp.
#define SDL_MAIN_HANDLED
#include "backend/computermanager.h"
#include "backend/computerseeker.h"
#include "backend/seconddisplay.h"
#include "streaming/input/input.h"

#include <QCoreApplication>
#include <QSemaphore>
#include <QTemporaryDir>
#include <QThreadPool>

static bool leavesControllersWithMainStream()
{
    SDL_SetMainReady();
    SdlInputHandler input(*StreamingPreferences::get(), 1920, 1080);
    return SDL_WasInit(SDL_INIT_GAMECONTROLLER | SDL_INIT_JOYSTICK) == 0;
}

static bool waitsForTheLink()
{
    // Hold the manual lookup and deliver the saved address first.
    auto* pool = QThreadPool::globalInstance();
    pool->setMaxThreadCount(1);
    QSemaphore started, release;
    pool->start([&] { started.release(); release.acquire(); });
    started.acquire();

    auto* prefs = StreamingPreferences::get();
    prefs->enableMdns = false;
    ComputerManager manager(prefs);
    ComputerSeeker seeker(&manager, QStringLiteral("127.0.0.1:48989"));
    QSettings settings;
    NvComputer computer(settings);
    computer.state = NvComputer::CS_ONLINE;
    computer.manualAddress = NvAddress(QStringLiteral("127.0.0.1"), 48989);
    computer.activeAddress = NvAddress(QStringLiteral("192.0.2.1"), 48989);
    int found = 0;
    QObject::connect(&seeker, &ComputerSeeker::computerFound, &manager,
                     [&](NvComputer*) { ++found; });
    seeker.start(10000);
    emit manager.computerStateChanged(&computer);
    const bool waited = found == 0;
    computer.activeAddress = computer.manualAddress;
    emit manager.computerStateChanged(&computer);
    pool->clear();
    release.release();
    pool->waitForDone();
    return waited && found == 1;
}

static bool waitsForQuitReply()
{
    // Keep the cancel request in the queue. No request goes to a PC.
    auto* pool = QThreadPool::globalInstance();
    pool->setMaxThreadCount(1);
    QSemaphore started, release;
    pool->start([&] { started.release(); release.acquire(); });
    started.acquire();

    ComputerManager manager(nullptr);
    QSettings settings;
    NvComputer computer(settings);
    computer.currentGameId = 0;
    int replies = 0;
    QObject::connect(&manager, &ComputerManager::computerStateChanged, &manager,
                     [&](NvComputer* found) { manager.quitRunningApp(found); });
    QObject::connect(&manager, &ComputerManager::quitAppCompleted, &manager,
                     [&](QVariant) { ++replies; });
    bool updated = QMetaObject::invokeMethod(&manager, "handleComputerStateChanged",
                                              Qt::DirectConnection, Q_ARG(NvComputer*, &computer));
    pool->clear();
    release.release();
    pool->waitForDone();
    return updated && replies == 0;
}

int main(int argc, char** argv)
{
    QCoreApplication app(argc, argv);
    QTemporaryDir dir;
    if (!dir.isValid()) {
        return 1;
    }
    QCoreApplication::setOrganizationName("AntcloudTest");
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, dir.path());
    SecondDisplay::setEnabled(true);
    return leavesControllersWithMainStream() && waitsForTheLink() && waitsForQuitReply() ? 0 : 1;
}
