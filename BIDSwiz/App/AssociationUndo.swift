// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import AppKit

/// Limit association undo to the relationship and any acq repair committed with it.
private struct AssociationState: Equatable {
    let links: [ScanAssociation]
    let edits: [AssociationPairEdit]?
    let disconnected: Set<ScanPairKey>?
    let dismissed: Set<String>?
    let dismissedTargets: [String: Set<String>]?
    let automatic: Bool?
    let recipes: [AssociationRecipe]
    let matchEchoes: Bool
    let labels: [String: String]

    @MainActor init(_ store: AppStore) {
        let workspace = store.workspace
        links = workspace.associations
        edits = workspace.associationPairEdits
        disconnected = workspace.disconnectedPairs
        dismissed = workspace.dismissedAutomaticAssociationIDs
        dismissedTargets = workspace.dismissedAutomaticTargets
        automatic = workspace.autoAssociateBlips
        recipes = store.config.associationRules
        matchEchoes = store.config.matchBlipEchoes
        labels = Dictionary(uniqueKeysWithValues: workspace.series.compactMap { scan in
            scan.filenameLabels?["acq"].map { (scan.id, $0) }
        })
    }

    @MainActor func apply(to store: AppStore, replacing other: Self) {
        var work = store.workspace
        if links != other.links { work.associations = links }
        if edits != other.edits { work.associationPairEdits = edits }
        if disconnected != other.disconnected { work.disconnectedPairs = disconnected }
        if dismissed != other.dismissed { work.dismissedAutomaticAssociationIDs = dismissed }
        if dismissedTargets != other.dismissedTargets { work.dismissedAutomaticTargets = dismissedTargets }
        if automatic != other.automatic { work.autoAssociateBlips = automatic }
        if labels != other.labels {
            for i in work.series.indices {
                let id = work.series[i].id
                guard labels[id] != other.labels[id], work.series[i].filenameLabels?["acq"] == other.labels[id] else { continue }
                var values = work.series[i].filenameLabels ?? [:]
                values["acq"] = labels[id]
                work.series[i].filenameLabels = values.isEmpty ? nil : values
            }
        }
        if recipes != other.recipes { store.config.associationRules = recipes; store.dirty = true }
        if matchEchoes != other.matchEchoes { store.config.matchBlipEchoes = matchEchoes; store.dirty = true }
        store.workspace = work
        store.assessments = NativeRules.assess(work, store.config)
    }
}

extension AppStore {
    func changeAssociations(_ name: String, _ change: () -> Void) {
        let before = AssociationState(self)
        change()
        let after = AssociationState(self)
        if before != after { registerAssociationUndo(name, restore: before, replacing: after) }
    }

    private func registerAssociationUndo(_ name: String, restore: AssociationState, replacing current: AssociationState) {
        guard let manager = associationUndoManager else { return }
        manager.registerUndo(withTarget: self) { store in
            store.associationRevision += 1
            restore.apply(to: store, replacing: current)
            store.registerAssociationUndo(name, restore: current, replacing: restore)
        }
        manager.setActionName(name)
    }

    func breakAssociation(_ pairs: [AssociationPair]) {
        changeAssociations("Break Association") {
            var removed = workspace.disconnectedPairs ?? []
            for pair in pairs {
                removed.insert(ScanPairKey(pair.sources, pair.target))
            }
            workspace.disconnectedPairs = removed
        }
        assessments = NativeRules.assess(workspace, config)
    }
}
