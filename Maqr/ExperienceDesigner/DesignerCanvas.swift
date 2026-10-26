//
//  DesignerCanvas.swift
//  Maqr
//
//  The guest page beside the designer's form when the screen has room for
//  both — the inner display of iPhone Duo above all, where the form and the
//  page each take a half of the open book, or stand one above the other when
//  it is folded like a laptop.
//

import ExperienceModel
import GuestExperience
import SwiftUI
import UIKit

/// The phone the canvas draws the guest page on. Guests open their links on
/// all three, so the author can check each.
enum CanvasDevice: String, CaseIterable, Identifiable {
    case iPhone
    case duoClosed
    case duoOpen

    var id: Self { self }

    /// The screen, in points.
    var screen: CGSize {
        switch self {
        case .iPhone: CGSize(width: 402, height: 874)
        case .duoClosed: CGSize(width: 466, height: 678)
        case .duoOpen: CGSize(width: 951, height: 669)
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .iPhone: 56
        case .duoClosed: 44
        case .duoOpen: 38
        }
    }

    var name: String {
        switch self {
        case .iPhone: String(localized: "iPhone")
        case .duoClosed: String(localized: "iPhone Duo, closed")
        case .duoOpen: String(localized: "iPhone Duo, open")
        }
    }

    var symbol: String {
        switch self {
        case .iPhone: "iphone"
        case .duoClosed: "rectangle.portrait"
        case .duoOpen: "book.pages"
        }
    }

    /// An open Duo is regular width, and the page lays out for it so.
    var sizeClass: UIUserInterfaceSizeClass { self == .duoOpen ? .regular : .compact }
}

/// The guest page on a phone on the desk, following the step the form is on.
/// Opening a section in the page — a tile, a tab, a chip — tells the form to
/// edit it, so the author can point at what they want to change.
struct DesignerCanvas: View {
    let experience: GuestExperience
    /// The section the form is on, as a link's fragment.
    let focus: String
    /// The form's step, named and drawn as the step rail does.
    let title: String
    let symbol: String
    /// A section the author opened in the page, by block id.
    let onPage: (String) -> Void
    /// The page over everything.
    let expand: () -> Void

    @AppStorage("designer.canvasDevice") private var device: CanvasDevice = .iPhone

    private let bezel: CGFloat = 10

    var body: some View {
        GeometryReader { proxy in
            // Folded like a laptop the canvas has half the height: the
            // caption joins the header rather than taking a row of its own.
            let roomy = proxy.size.height > 560
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    devicePicker
                    Spacer(minLength: 8)
                    if !roomy { caption }
                    Spacer(minLength: 8)
                    expandButton
                }
                GeometryReader { room in
                    let outer = CGSize(width: device.screen.width + bezel * 2, height: device.screen.height + bezel * 2)
                    let scale = min(1, room.size.width / outer.width, room.size.height / outer.height)
                    phone(scale: scale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if roomy {
                    VStack(spacing: 6) {
                        caption
                        Text("Open a section in the page to edit it.")
                            .font(.app(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background { Desk() }
        .animation(.smooth(duration: 0.35), value: device)
    }

    private func phone(scale: CGFloat) -> some View {
        let screen = device.screen
        let body = RoundedRectangle(cornerRadius: device.cornerRadius + bezel, style: .continuous)
        return GuestPageHost(experience: experience, focus: focus, sizeClass: device.sizeClass, onPage: onPage)
            .frame(width: screen.width, height: screen.height)
            .clipShape(RoundedRectangle(cornerRadius: device.cornerRadius, style: .continuous))
            // Where an open Duo folds: what a guest's book pose hides.
            .overlay { if device == .duoOpen { Fold() } }
            .padding(bezel)
            .background(body.fill(.black))
            .overlay(body.strokeBorder(.white.opacity(0.16), lineWidth: 1.5))
            .scaleEffect(scale)
            .frame(width: (screen.width + bezel * 2) * scale, height: (screen.height + bezel * 2) * scale)
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Preview on \(device.name)"))
    }

    private var devicePicker: some View {
        Menu {
            Picker("See it on", selection: $device) {
                ForEach(CanvasDevice.allCases) { device in
                    Label(device.name, systemImage: device.symbol).tag(device)
                }
            }
        } label: {
            Label(device.name, systemImage: device.symbol)
                .font(.app(.subheadline).weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
        }
        .accessibilityHint(Text("Choose the phone the page is drawn on"))
    }

    private var expandButton: some View {
        Button(action: expand) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.app(.subheadline).weight(.semibold))
                .frame(width: 34, height: 34)
                .background(.regularMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Preview full screen"))
    }

    private var caption: some View {
        Label(title, systemImage: symbol)
            .font(.app(.subheadline).weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .contentTransition(.interpolate)
            .animation(.smooth, value: title)
    }
}

/// The hinge's shadow down the middle of an open Duo.
private struct Fold: View {
    var body: some View {
        LinearGradient(
            colors: [.clear, .black.opacity(0.16), .white.opacity(0.10), .black.opacity(0.16), .clear],
            startPoint: .leading, endPoint: .trailing)
            .frame(width: 24)
            .allowsHitTesting(false)
    }
}

/// A dotted desk under the phone.
private struct Desk: View {
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 18
            var dots = Path()
            for x in stride(from: spacing / 2, to: size.width, by: spacing) {
                for y in stride(from: spacing / 2, to: size.height, by: spacing) {
                    dots.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                }
            }
            context.fill(dots, with: .color(.primary.opacity(0.12)))
        }
        .background(Color(uiColor: .secondarySystemBackground))
        .ignoresSafeArea()
    }
}

/// The guest page in a hosting controller of its own, so it lays out for
/// the phone the canvas draws — its size classes — rather than for this
/// screen. Only the controllers' view joins the canvas; the controllers stay
/// out of the designer's. (The canvas sits beside the designer's navigation
/// stack, not in it: a hosted page still finds the stack around it, and the
/// page's own stack pushed its sections there.)
private struct GuestPageHost: UIViewRepresentable {
    let experience: GuestExperience
    let focus: String
    let sizeClass: UIUserInterfaceSizeClass
    let onPage: (String) -> Void

    final class Coordinator {
        let page: UIHostingController<GuestExperienceView>
        /// The page's root: a navigation controller with no bar, so the
        /// page's own navigation stack has one to stand in.
        let root: GuestPageRoot

        init(page: GuestExperienceView) {
            self.page = UIHostingController(rootView: page)
            // A phone on the desk has no status bar or toolbar over it.
            self.page.safeAreaRegions = []
            self.page.view.backgroundColor = .clear
            root = GuestPageRoot(rootViewController: self.page)
            root.setNavigationBarHidden(true, animated: false)
            root.view.backgroundColor = .clear
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeUIView(context: Context) -> UIView {
        let root = context.coordinator.root
        root.traitOverrides.horizontalSizeClass = sizeClass
        root.traitOverrides.verticalSizeClass = .regular
        return root.view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.page.rootView = page
        let root = context.coordinator.root
        if root.traitOverrides.horizontalSizeClass != sizeClass {
            root.traitOverrides.horizontalSizeClass = sizeClass
        }
    }

    private var page: GuestExperienceView {
        GuestExperienceView(experience: experience, focus: focus, onPage: onPage)
    }
}

/// The root of a guest page drawn inside the app — its bars keep the system
/// typeface, as they have in the App Clip (`UIFont.installAppTypeface`).
final class GuestPageRoot: UINavigationController {}
