// Antcloud fork modification: see MODIFICATIONS.md in the distributed source archive.
import QtQuick 2.0
import QtQuick.Controls 2.2
import SystemProperties 1.0

NavigableMessageDialog {
    // No Help button: it led to a page that does not exist.
    standardButtons: Dialog.Ok
}
