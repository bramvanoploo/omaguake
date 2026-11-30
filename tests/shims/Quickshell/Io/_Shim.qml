pragma Singleton
import QtQuick

// Test-visible registry: shim instances register here so tests can find the
// Process/FileView/StdioCollector objects created inside components under
// test (they carry ids that are file-scoped in the sources).
QtObject {
    property var processes: []
    property var fileviews: []
    property var stdioCollectors: []
}
