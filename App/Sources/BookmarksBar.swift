import SwiftUI
import IndexCore

// Source: issue #28 supplies the header and search prompt. Actions and empty-library
// copy come from SavedSearchesView, and rows use the shared library's saved searches.
struct BookmarksBar: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var library: WorkspaceLibrary
    @Binding var isVisible: Bool
    @State private var search = ""
    @State private var editing: SavedSearch?
    @State private var openedID: SavedSearch.ID?

    var body: some View {
        let matches = library.savedSearches(matching: search)
        let current = model.workspaceSnapshot
        let selectedID = matches.first { $0.id == openedID && $0.state == current }?.id
            ?? matches.first { $0.state == current }?.id
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Bookmarks").font(.headline)
                Spacer()
                Button("Save current search", systemImage: "plus") {
                    editing = SavedSearch(name: current.query, state: current)
                }.help("Save current search")
                Button("Close", systemImage: "xmark") {
                    isVisible = false
                    model.focusSearch()
                }.help("Close")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .padding(.horizontal, 4)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search bookmarks", text: $search)
                    .textFieldStyle(.plain)
                    .onSubmit { if let first = matches.first { open(first) } }
                if !search.isEmpty {
                    // Source: the clear control in SearchField, scoped to this filter.
                    Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8).frame(height: 28)
            .background(.quaternary, in: Capsule())
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if library.archive.savedSearches.isEmpty {
                        Text("Save a search to keep its query and options.")
                            .font(.callout).foregroundStyle(.secondary).padding(4)
                    } else if matches.isEmpty {
                        // Source: the local search returned no rows. Use macOS's search empty state.
                        ContentUnavailableView.search
                    }
                    ForEach(matches) { saved in
                        bookmark(saved, selected: saved.id == selectedID)
                    }
                }
            }
            if let error = library.storageError {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 12)
        .frame(minWidth: 190, idealWidth: 240, maxWidth: 280, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $editing) { saved in SavedSearchEditor(saved: saved, library: library) }
    }

    private func bookmark(_ saved: SavedSearch, selected: Bool) -> some View {
        Button { open(saved) } label: {
            HStack(spacing: 8) {
                Image(systemName: saved.isCustomFilter ? "line.3.horizontal.decrease.circle" : "bookmark")
                    .foregroundStyle(Styling.accent).frame(width: 16)
                Text(saved.name).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(selected ? Styling.accent.opacity(0.20) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(saved.state.query.isEmpty || saved.name == saved.state.query
              ? saved.name : saved.name + "\n" + saved.state.query)
        .contextMenu { SavedSearchActions(model: model, saved: saved, editing: $editing) }
    }

    private func open(_ saved: SavedSearch) {
        openedID = saved.id
        model.openSavedSearch(saved)
    }
}
