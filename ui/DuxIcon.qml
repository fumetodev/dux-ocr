import QtQuick
import QtQuick.Shapes

// The Dux OCR mark ("Framed D"): selection corners around a letter D.
// Drawn as a vector shape so it takes any theme colour and stays sharp at any size.
// Same paths as assets/dux-ocr.svg (24 × 24 view box).
Item {
    id: root

    property real size: 24
    property color color: "white"
    // Stroke width in view-box units; slightly heavier when small so it holds up in the bar
    property real weight: size <= 22 ? 2.1 : 1.8

    implicitWidth: size
    implicitHeight: size

    Shape {
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: root.color
            strokeWidth: root.weight
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg {
                path: "M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2M9 8h2.5a4 4 0 0 1 0 8H9z"
            }
        }
    }
}
