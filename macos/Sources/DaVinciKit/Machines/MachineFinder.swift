import Foundation

extension MachineWorkspace {
    /// Finder rows for every known machine, then its hidden windows. The
    /// window rows carry the machine name so two "Build" windows on two Macs
    /// stay distinguishable.
    public func finderItems(hiddenWindows: [HiddenWindowEntry] = []) -> [FinderItem] {
        let groups = hiddenGroups(from: hiddenWindows)
        let counts = Dictionary(uniqueKeysWithValues: groups.map { ($0.machine, $0.windows.count) })
        var items = order.compactMap { id -> FinderItem? in
            guard let machine = machines[id] else { return nil }
            return FinderItem.machine(machine, hiddenWindows: counts[id] ?? 0)
        }
        for group in groups {
            for entry in group.windows {
                items.append(
                    FinderItem.hiddenWindow(
                        id: entry.id.rawValue,
                        title: entry.title,
                        detail: group.displayName
                    )
                )
            }
        }
        return items
    }
}
