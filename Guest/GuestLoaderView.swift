//
//  GuestLoaderView.swift
//  Maqr
//
//  A link in, an experience out: the App Clip's whole screen, and the app's
//  Launch.
//

import GuestExperience
import MaqrDashboard
import SwiftUI

struct GuestLoaderView: View {
    let link: GuestLink
    private let client: MaqrClient
    @State private var loader: GuestLoader
    @State private var gettingHelp = false
    @Environment(\.openURL) private var openURL

    init(link: GuestLink, client: MaqrClient) {
        self.link = link
        self.client = client
        _loader = State(initialValue: GuestLoader(client: client))
    }

    var body: some View {
        Group {
            switch loader.state {
            case .loading:
                LoadingMark()
            case .loaded(let experience, let connection):
                GuestExperienceView(experience: experience, connection: connection, focus: link.slug, table: link.table)
                    .id(experience.uuid)
                    .transition(.opacity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't open this", systemImage: "qrcode.viewfinder")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await loader.load(link) } }
                        .buttonStyle(.borderedProminent)
                    Button("Open on the web") { openURL(link.webURL(site: loader.site)) }
                    // maQR support, with the page that failed attached (Guest/SupportViews.swift).
                    Button("Get help") { gettingHelp = true }
                }
                .sheet(isPresented: $gettingHelp) {
                    SupportClipRoot(client: client, experienceId: link.id, category: .guestPage)
                }
            }
        }
        .animation(.smooth(duration: 0.45), value: loader.isLoaded)
        .task(id: link) { await loader.load(link) }
    }
}

extension GuestLoader {
    var isLoaded: Bool {
        if case .loaded = state { return true }
        return false
    }
}

/// The maQR mark breathing while a page is read.
struct LoadingMark: View {
    @State private var isBreathing = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "qrcode")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color(guestHex: GuestPalette.gold))
                .scaleEffect(isBreathing ? 1.06 : 0.94)
                .opacity(isBreathing ? 1 : 0.6)
            ProgressView().tint(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(guestHex: GuestPalette.ink).ignoresSafeArea())
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { isBreathing = true }
        }
    }
}
