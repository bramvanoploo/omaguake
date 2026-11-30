import QtQuick

// Base type for quickshell's QML singletons (qs.Commons singletons extend
// it). Plain QtObject is enough for property access from tests, but QML
// demands an explicit default property so sources can declare child
// Process/FileView objects inline.
QtObject {
    default property list<QtObject> children
}
