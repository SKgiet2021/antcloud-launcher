// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
#pragma once

#include <QCryptographicHash>
#include <QByteArray>

namespace MappingIntegrity
{
// SHA-256 of the gamecontrollerdb.txt shipped in this build. The upstream
// file is only accepted if it matches this pin; otherwise the bundled copy is
// kept and the download is discarded.
inline constexpr char Sha256[] =
    "5c59a0f0b92508b2669af4d0bd167238d528dce327af033d5f0c6ce2a5e2dffa";

inline bool Matches(const QByteArray& data)
{
    return QCryptographicHash::hash(data, QCryptographicHash::Sha256).toHex() == Sha256;
}
}
