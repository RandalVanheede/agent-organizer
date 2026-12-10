import SwiftUI

struct MainSplitView: View {
    @Environment(AppState.self) private var appState
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        @Bindable var appState = appState
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(columnVisibility: $columnVisibility)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 400)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            DetailView(columnVisibility: $columnVisibility)
        }
        .sheet(item: Binding(
            get: { appState.newAgentPopoverFolderID.flatMap { appState.store.folder($0) } },
            set: { newValue in appState.newAgentPopoverFolderID = newValue?.id }
        )) { folder in
            NewAgentPopoverView(folder: folder)
        }
        .sheet(isPresented: $appState.quickOpenPresented) {
            QuickOpenView()
        }
        .alert(
            "Remove \"\(appState.folderPendingRemoval?.displayName ?? "")\"?",
            isPresented: Binding(
                get: { appState.folderPendingRemoval != nil },
                set: { if !$0 { appState.folderPendingRemoval = nil } }
            ),
            presenting: appState.folderPendingRemoval
        ) { folder in
            Button("Remove, Keep Agents Running", role: .none) {
                appState.removeFolder(folder, killAgents: false)
            }
            Button("Remove and Kill Agents", role: .destructive) {
                appState.removeFolder(folder, killAgents: true)
            }
            Button("Cancel", role: .cancel) {
                appState.folderPendingRemoval = nil
            }
        } message: { folder in
            Text("This folder has \(appState.store.agents(in: folder.id).count) agent(s). They keep running in tmux unless you choose to kill them.")
        }
        .alert(
            appState.missingFolders.count == 1 ? "Folder no longer exists" : "\(appState.missingFolders.count) folders no longer exist",
            isPresented: Binding(
                get: { !appState.missingFolders.isEmpty },
                set: { if !$0 { appState.removeMissingFolders() } } // Remove is the only way out
            )
        ) {
            Button("Remove") {}
        } message: {
            Text(appState.missingFolders.map { $0.path.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: "\n")
                + "\n\nThey will be removed from the sidebar. Agents still running in them stay available under Unmanaged Sessions.")
        }
    }
}
