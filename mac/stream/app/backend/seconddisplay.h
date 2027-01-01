#pragma once

#include <QString>

// The second-display instance of the client, started with --second-display.
// It keeps its own settings and announces nothing to the launcher.
namespace SecondDisplay {
    void setEnabled(bool enabled);
    bool isEnabled();

    QString applicationName();
    QString windowTitle();
    QString logPrefix();
}
