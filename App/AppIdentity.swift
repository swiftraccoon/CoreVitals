import Foundation

/// The app's reverse-DNS identity, taken from the bundle rather than hardcoded.
///
/// Used as the logging subsystem and as the prefix for the CoreBluetooth restore
/// identifier. Deriving it means the source carries no hardcoded developer-specific
/// identifier, while a machine-local bundle-ID override (project.local.yml) keeps an
/// existing install's identity — and with it AccessorySetupKit authorizations, the
/// restoration session, and Health source attribution — stable across rebuilds.
enum AppIdentity {
    static let subsystem = Bundle.main.bundleIdentifier ?? "CoreVitals"
}
