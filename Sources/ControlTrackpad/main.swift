import Foundation

// ControlTrackpad — created by Çağan Aydınoğlu (@caganaydinoglu)
//
// Entry point. Bootstraps NSApplication manually (no SwiftUI `App`/`@main`
// scene graph) so the app can run fully as a menu-bar accessory from SPM
// and from the hand-built .app bundle.
AppBootstrap.bootstrap()
