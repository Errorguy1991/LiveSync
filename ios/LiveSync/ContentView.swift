import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @State private var selectedTab: Tab = .installed

    enum Tab: Hashable {
        case installed
        case channel
        case settings
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationView {
                InstalledAppsView(openSettings: { selectedTab = .settings })
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("Installed", systemImage: "square.grid.2x2.fill")
            }
            .badge(store.updateCount > 0 ? store.updateCount : 0)
            .tag(Tab.installed)

            NavigationView {
                ChannelFeedView()
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("@\(store.channelUsername)", systemImage: "paperplane.fill")
            }
            .tag(Tab.channel)

            NavigationView {
                SettingsView()
            }
            .navigationViewStyle(.stack)
            .tabItem {
                Label("Settings", systemImage: "gearshape.fill")
            }
            .tag(Tab.settings)
        }
        .overlay(alignment: .bottom) {
            DownloadBannerView()
                .padding(.bottom, 54)
        }
        .sheet(isPresented: Binding(
            get: { store.shareFileURL != nil },
            set: { if !$0 { store.onShareSheetDismissed() } }
        )) {
            if let url = store.shareFileURL {
                ShareSheet(url: url)
            }
        }
    }
}
