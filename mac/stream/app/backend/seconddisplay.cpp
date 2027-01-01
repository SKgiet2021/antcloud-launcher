#include "seconddisplay.h"

namespace {
bool s_Enabled = false;
}

void SecondDisplay::setEnabled(bool enabled)
{
    s_Enabled = enabled;
}

bool SecondDisplay::isEnabled()
{
    return s_Enabled;
}

QString SecondDisplay::applicationName()
{
    return QStringLiteral("Antcloud Second Display");
}

QString SecondDisplay::windowTitle()
{
    return QStringLiteral("Antcloud second display");
}

QString SecondDisplay::logPrefix()
{
    return QStringLiteral("AntcloudSecondDisplay-");
}
