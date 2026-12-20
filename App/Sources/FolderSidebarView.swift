import SwiftUI
import IndexCore

struct FolderSidebarView: View {
    let snapshot: FolderSnapshot?
    let selectedScope: FolderSearchScope?
    let onSelect: (FolderSearchScope?) -> Void
    @ObservedObject var treeState: FolderSidebarState
    @ObservedObject var library: WorkspaceLibrary
    @EnvironmentObject private var model: AppModel
    @State private var favouritesOpen = true
    @State private var bookmarksOpen = true
    @State private var editing: SavedSearch?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Source: the owner's requested indexed-folder selection controls.
            Text("Folders").font(.headline).padding(12)
            Button { onSelect(nil) } label: {
                Label("All Indexed Folders", systemImage: "internaldrive")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(selectedScope == nil ? Styling.accent.opacity(0.20) : .clear,
                                in: Capsule())
            }.buttonStyle(.plain).padding(.horizontal, 4)
            GeometryReader { space in
                VStack(spacing: 0) {
                    FolderOutlineView(snapshot: snapshot, selection: selectedScope,
                                      state: treeState, onSelect: onSelect, library: library)
                        .frame(height: min(CGFloat(max(1, treeState.rowCount)) * 30 + 14,
                                           max(36, space.size.height * 0.58)))
                    Divider().padding(.horizontal, 12)
                    shortcuts
                }
            }
            // Source: NSOutlineView's native multiple selection and this search's context menu.
            Text("Shift-click a range. Command-click individual folders. Right-click to exclude.")
                .font(.caption).foregroundStyle(.secondary).padding(10)
        }
        .frame(minWidth: 180, idealWidth: 230, maxWidth: 320, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $editing) { SavedSearchEditor(saved: $0, library: library) }
    }

    // Source: issue #30 specifies both sections and their order. Rows come
    // from pinned index paths and the same saved searches as BookmarksBar.
    private var shortcuts: some View {
        let saved = library.archive.savedSearches
        let active = model.selectedBookmarkID(in: saved)
        let paths = selectedScope?.included.map(\.path) ?? []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                section("Favourites", icon: "star", open: $favouritesOpen) {
                    Button("Add to Favourites", systemImage: "plus") {
                        library.setFavourite(paths, enabled: true)
                        favouritesOpen = true
                    }
                    .disabled(paths.allSatisfy { library.isFavourite($0) })
                    .help("Add to Favourites")
                }
                if favouritesOpen {
                    ForEach(library.favouriteFolders, id: \.utf8Key) { path in
                        let name = (path as NSString).lastPathComponent
                        shortcut(name, icon: "folder", selected: model.folderScope?.path.utf8.elementsEqual(path.utf8) == true) {
                            onSelect(FolderSearchScope(included: [FolderScope(path: path)]))
                        }
                        .help(path)
                        .contextMenu {
                            Button("Remove from Favourites") { library.setFavourite([path], enabled: false) }
                        }
                    }
                }
                section("Saved Bookmarks", icon: "bookmark", open: $bookmarksOpen) {
                    Button("Save current search", systemImage: "plus") {
                        editing = SavedSearch(name: model.query, state: model.workspaceSnapshot)
                        bookmarksOpen = true
                    }.help("Save current search")
                }
                if bookmarksOpen {
                    ForEach(saved) { bookmark in
                        shortcut(bookmark.name, icon: "magnifyingglass", selected: active == bookmark.id) {
                            model.openSavedSearch(bookmark, keepSidebar: true)
                        }
                        .help(bookmark.state.query.isEmpty ? bookmark.name : bookmark.state.query)
                        .contextMenu { SavedSearchActions(model: model, saved: bookmark, editing: $editing) }
                    }
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
        }
    }

    private func section(_ title: String, icon: String, open: Binding<Bool>,
                         @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 6) {
            Button { open.wrappedValue.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 10).foregroundStyle(.secondary)
                    Image(systemName: icon).foregroundStyle(Styling.accent).frame(width: 16)
                    Text(title).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            action().labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .padding(.horizontal, 6).frame(height: 28)
    }

    private func shortcut(_ title: String, icon: String, selected: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
                Text(title).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, 22).padding(.trailing, 6)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(selected ? Styling.accent.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private extension String {
    var utf8Key: [UInt8] { Array(utf8) }
}
