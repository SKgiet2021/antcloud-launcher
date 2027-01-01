#pragma once

#include <QString>
#include <QStringList>

// Commands for the second display (the engine starts the client with
// --second-display). The host is an address with the Apollo base port, for
// example 127.0.0.1:48989 or the link address with :48989.
//
//   Antcloud stream <host> "Virtual Display" --second-display [stream options]
//   Antcloud pair --second-display --pin <pin> <host>
//       one line on stdout: {"ok":true} or
//       {"ok":false,"reason":"notPaired|noHost|wrongPin|other"}, exit 0 or 1
//   Antcloud list --second-display <host>
//       one line on stdout: {"ok":true,"apps":["..."]} or
//       {"ok":false,"reason":"notPaired|noHost|other"}, exit 0 or 1
//   Antcloud quit --second-display <host>
//       one line on stdout: {"ok":true} or
//       {"ok":false,"reason":"notPaired|noHost|other"}, exit 0 or 1
//
// Pair, list and quit use the second display's own settings store, print no
// other stdout and open no window. stream opens only the stream window.
namespace SecondDisplayCli {
int runQuiet(const QString& action, const QStringList& args);
int runStream(const QStringList& args);
}
