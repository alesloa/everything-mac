import SwiftUI
import IndexCore

struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onChange: () -> Void
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            FolderSidebarToggle(model: model).frame(width: 38, height: 36)
                .glassSurface(in: Capsule())
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search everything…", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 15))
                    .focused(focused)
                    .onChange(of: text) { onChange() }
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("Clear search").accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 36)
            .glassSurface(in: Capsule())
            SearchFiltersButton(model: model, workspace: model.workspace)
                .controlSize(.large)
            BookmarksBarToggle(workspace: model.workspace)
        }
        .padding(.vertical, 10)
    }
}

// Source: the bookmarks bar requested in issue #28 and its current window visibility.
private struct BookmarksBarToggle: View {
    @ObservedObject var workspace: SearchWorkspaceController

    var body: some View {
        Toggle(isOn: $workspace.bookmarksBarVisible) {
            Image(systemName: workspace.bookmarksBarVisible ? "bookmark.fill" : "bookmark")
                .foregroundStyle(workspace.bookmarksBarVisible ? Styling.accent : Color.primary)
                .frame(width: 38, height: 36)
                .contentShape(Capsule())
        }
        .toggleStyle(.button).buttonStyle(.plain)
        .glassSurface(in: Capsule())
        .help("Bookmarks Bar").accessibilityLabel("Bookmarks Bar")
    }
}
