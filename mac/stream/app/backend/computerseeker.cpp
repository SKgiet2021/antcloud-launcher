#include "computerseeker.h"
#include "computermanager.h"
#include "seconddisplay.h"
#include <QTimer>

ComputerSeeker::ComputerSeeker(ComputerManager *manager, QString computerName, QObject *parent)
    : QObject(parent), m_ComputerManager(manager), m_ComputerName(computerName),
      m_TimeoutTimer(new QTimer(this))
{
    // If we know this computer, send a WOL packet to wake it up in case it is asleep.
    // The second display only uses the ports its host reports; no wake packets.
    if (!SecondDisplay::isEnabled()) {
        for (NvComputer * computer: m_ComputerManager->getComputers()) {
            if (this->matchComputer(computer)) {
                computer->wake();
            }
        }
    }

    m_TimeoutTimer->setSingleShot(true);
    connect(m_TimeoutTimer, &QTimer::timeout,
            this, &ComputerSeeker::onTimeout);
    connect(m_ComputerManager, &ComputerManager::computerStateChanged,
            this, &ComputerSeeker::onComputerUpdated);
}

void ComputerSeeker::start(int timeout)
{
    m_TimeoutTimer->start(timeout);
    // Seek desired computer by both connecting to it directly (this may fail
    // if m_ComputerName is UUID, or the name that doesn't resolve to an IP
    // address) and by polling it using mDNS, hopefully one of these methods
    // would find the host
    m_ComputerManager->addNewHostManually(m_ComputerName);
    // The second display has one link. Saved PC addresses can be unreachable
    // from the Mac, and even an interrupted poll must finish before exit.
    if (!SecondDisplay::isEnabled()) {
        m_ComputerManager->startPolling();
    }
}

void ComputerSeeker::onComputerUpdated(NvComputer *computer)
{
    if (!m_TimeoutTimer->isActive()) {
        return;
    }
    if (matchComputer(computer) && isOnline(computer)) {
        if (!SecondDisplay::isEnabled()) {
            m_ComputerManager->stopPollingAsync();
        }
        m_TimeoutTimer->stop();
        emit computerFound(computer);
    }
}

bool ComputerSeeker::matchComputer(NvComputer *computer) const
{
    QString value = m_ComputerName.toLower();

    if (SecondDisplay::isEnabled()) {
        return computer->activeAddress.toString().toLower() == value ||
                computer->activeAddress.address().toLower() == value;
    }

    if (computer->name.toLower() == value || computer->uuid.toLower() == value) {
        return true;
    }

    for (const NvAddress& addr : computer->uniqueAddresses()) {
        if (addr.address().toLower() == value || addr.toString().toLower() == value) {
            return true;
        }
    }

    return false;
}

bool ComputerSeeker::isOnline(NvComputer *computer) const
{
    return computer->state == NvComputer::CS_ONLINE;
}

void ComputerSeeker::onTimeout()
{
    m_TimeoutTimer->stop();
    if (!SecondDisplay::isEnabled()) {
        m_ComputerManager->stopPollingAsync();
    }
    emit errorTimeout();
}
