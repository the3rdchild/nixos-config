
// One strip per slot; occupiedIndicators masks them into pills.
Repeater {
    model: wsModel.shownCount
    delegate: Rectangle {
        required property int index
        readonly property real slotWidth: occupiedIndicatorsBg.width / (root.vertical ? 1 : wsModel.shownCount)
        readonly property real slotHeight: occupiedIndicatorsBg.height / (root.vertical ? wsModel.shownCount : 1)
        x: root.vertical ? 0 : index * slotWidth
        y: root.vertical ? index * slotHeight : 0
        width: slotWidth
        height: slotHeight
        color: root.ownerColor(wsModel.getWorkspaceIdAt(index))
        Behavior on color {
            animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
        }
    }
}
