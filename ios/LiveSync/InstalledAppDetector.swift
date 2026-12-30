import Foundation
import UIKit

enum InstalledAppDetector {
    struct KnownApp {
        let name: String
        let bundleID: String
        let scheme: String
    }

    static let catalog: [KnownApp] = [
        KnownApp(name: "YouTube", bundleID: "com.google.ios.youtube", scheme: "youtube"),
        KnownApp(name: "YouTube Music", bundleID: "com.google.ios.youtubemusic", scheme: "youtubemusic"),
        KnownApp(name: "Spotify", bundleID: "com.spotify.client", scheme: "spotify"),
        KnownApp(name: "Instagram", bundleID: "com.burbn.instagram", scheme: "instagram"),
        KnownApp(name: "TikTok", bundleID: "com.zhiliaoapp.musically", scheme: "snssdk1233"),
        KnownApp(name: "Reddit", bundleID: "com.reddit.Reddit", scheme: "reddit"),
        KnownApp(name: "Discord", bundleID: "com.hammerandchisel.discord", scheme: "discord"),
        KnownApp(name: "X / Twitter", bundleID: "com.atebits.Tweetie2", scheme: "twitter"),
        KnownApp(name: "Twitch", bundleID: "tv.twitch", scheme: "twitch"),
        KnownApp(name: "Snapchat", bundleID: "com.toyopagroup.picaboo", scheme: "snapchat"),
        KnownApp(name: "WhatsApp", bundleID: "net.whatsapp.WhatsApp", scheme: "whatsapp"),
        KnownApp(name: "Netflix", bundleID: "com.netflix.Netflix", scheme: "nflx"),
        KnownApp(name: "SoundCloud", bundleID: "com.soundcloud.TouchApp", scheme: "soundcloud"),
        KnownApp(name: "VLC", bundleID: "org.videolan.vlc-ios", scheme: "vlc-x-callback"),
        KnownApp(name: "Infuse", bundleID: "com.firecore.infuse", scheme: "infuse"),
        KnownApp(name: "Duolingo", bundleID: "com.duolingo.DuolingoMobile", scheme: "duolingo"),
        KnownApp(name: "Facebook", bundleID: "com.facebook.Facebook", scheme: "fb"),
        KnownApp(name: "Messenger", bundleID: "com.facebook.Messenger", scheme: "fb-messenger"),
        KnownApp(name: "Pinterest", bundleID: "pinterest", scheme: "pinterest"),
        KnownApp(name: "LinkedIn", bundleID: "com.linkedin.LinkedIn", scheme: "linkedin"),
        KnownApp(name: "Crunchyroll", bundleID: "com.crunchyroll.iphone", scheme: "crunchyroll"),
        KnownApp(name: "Disney+", bundleID: "com.disney.disneyplus", scheme: "disneyplus"),
        KnownApp(name: "Prime Video", bundleID: "com.amazon.aiv.AIVApp", scheme: "primevideo"),
        KnownApp(name: "Stremio", bundleID: "com.stremio.ios", scheme: "stremio"),
        KnownApp(name: "Deezer", bundleID: "com.deezer.Deezer", scheme: "deezer"),
        KnownApp(name: "TIDAL", bundleID: "com.aspiro.TIDAL", scheme: "tidal"),
        KnownApp(name: "Apollo", bundleID: "com.christianselig.Apollo", scheme: "apollo"),
        KnownApp(name: "Musi", bundleID: "com.musi.app", scheme: "musi"),
        KnownApp(name: "Procreate", bundleID: "com.savageinteractive.procreate", scheme: "procreate"),
        KnownApp(name: "Goodnotes", bundleID: "com.goodnotesapp.x", scheme: "goodnotes"),
        KnownApp(name: "Notability", bundleID: "com.gingerlabs.Notability", scheme: "notability"),
        KnownApp(name: "CapCut", bundleID: "com.lemon.lvoverseas", scheme: "capcut"),
        KnownApp(name: "Lightroom", bundleID: "com.adobe.lrmobile", scheme: "lightroom"),
        KnownApp(name: "Picsart", bundleID: "com.picsart.studio", scheme: "picsart"),
        KnownApp(name: "Photoshop", bundleID: "com.adobe.photoshop.ios", scheme: "photoshop"),
        KnownApp(name: "Facetune", bundleID: "com.lightricks.Facetune2", scheme: "facetune"),
        KnownApp(name: "InShot", bundleID: "com.camerasideas.InstaShot", scheme: "inshot"),
        KnownApp(name: "Locket", bundleID: "com.locket.Locket", scheme: "locket"),
        KnownApp(name: "BeReal", bundleID: "AlexisBarreyat.BeReal", scheme: "bereal"),
        KnownApp(name: "Threads", bundleID: "com.burbn.barcelona", scheme: "threads"),
        KnownApp(name: "Bluesky", bundleID: "xyz.blueskyweb.app", scheme: "bluesky"),
        KnownApp(name: "Notion", bundleID: "notion.id", scheme: "notion"),
        KnownApp(name: "Obsidian", bundleID: "md.obsidian", scheme: "obsidian"),
        KnownApp(name: "Brave", bundleID: "com.brave.ios.browser", scheme: "brave"),
        KnownApp(name: "Firefox", bundleID: "org.mozilla.ios.Firefox", scheme: "firefox"),
        KnownApp(name: "Chrome", bundleID: "com.google.chrome.ios", scheme: "googlechrome")
    ]

    @MainActor
    static func detectInstalledApps(tracked: [TrackedApp]) -> [InstalledApp] {
        let app = UIApplication.shared
        var results: [InstalledApp] = []
        var seenNames = Set<String>()

        // 1. Add user-tracked apps first (they carry exact installed version info).
        for t in tracked {
            let key = t.name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            seenNames.insert(key)
            results.append(
                InstalledApp(
                    name: t.name,
                    bundleID: t.bundleID,
                    version: t.version,
                    buildVersion: "",
                    path: "tracked://\(key)",
                    source: .manual,
                    iconData: nil,
                    isLiveContainerGuest: false
                )
            )
        }

        // 2. Probe installed apps on the iPad via LSApplicationQueriesSchemes.
        for known in catalog {
            let key = known.name.lowercased()
            if seenNames.contains(key) { continue }
            guard let url = URL(string: "\(known.scheme)://") else { continue }
            if app.canOpenURL(url) {
                seenNames.insert(key)
                results.append(
                    InstalledApp(
                        name: known.name,
                        bundleID: known.bundleID,
                        version: "",
                        buildVersion: "",
                        path: "scheme://\(known.scheme)",
                        source: .detected,
                        iconData: nil,
                        isLiveContainerGuest: false
                    )
                )
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
