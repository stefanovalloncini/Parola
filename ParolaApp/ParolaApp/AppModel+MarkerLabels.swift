import Foundation

extension AppModel {
    /// The labels the marker menus offer, in their order; none hides the menus.
    var offeredMarkerLabels: [String] {
        MarkerLabels.offered(settings.markerLabels)
    }

    var canAddMarkerLabel: Bool {
        settings.markerLabels.count < MarkerLabels.maxCount
    }

    /// An empty label at the end of the list, for the user to type, while the list has room.
    func addMarkerLabel() {
        guard canAddMarkerLabel else { return }
        settings.markerLabels.append("")
    }

    func renameMarkerLabel(at index: Int, to text: String) {
        guard settings.markerLabels.indices.contains(index) else { return }
        let typed = MarkerLabels.typed(text)
        if settings.markerLabels[index] != typed { settings.markerLabels[index] = typed }
    }

    /// Moves the label `offset` places, up for a negative one, stopping at either end.
    func moveMarkerLabel(at index: Int, by offset: Int) {
        guard settings.markerLabels.indices.contains(index) else { return }
        let to = min(max(index + offset, 0), settings.markerLabels.count - 1)
        guard to != index else { return }
        var labels = settings.markerLabels
        labels.insert(labels.remove(at: index), at: to)
        settings.markerLabels = labels
    }

    func removeMarkerLabel(at index: Int) {
        guard settings.markerLabels.indices.contains(index) else { return }
        settings.markerLabels.remove(at: index)
    }
}
