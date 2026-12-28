import ExactAppModules
import SwiftUI

// The sweep from Miwa.icon, sized for the postage stamp.
private struct MiwaMark: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: 158, y: 365))
            p.addCurve(to: CGPoint(x: 817, y: 444), control1: CGPoint(x: 347, y: 327), control2: CGPoint(x: 693, y: 352))
            p.addCurve(to: CGPoint(x: 679, y: 698), control1: CGPoint(x: 902, y: 507), control2: CGPoint(x: 820, y: 639))
            p.addCurve(to: CGPoint(x: 681, y: 520), control1: CGPoint(x: 744, y: 623), control2: CGPoint(x: 752, y: 565))
            p.addCurve(to: CGPoint(x: 158, y: 365), control1: CGPoint(x: 575, y: 453), control2: CGPoint(x: 333, y: 380))
        }.applying(CGAffineTransform(scaleX: rect.width / 1024, y: rect.height / 1024))
    }
}

private struct MailArtwork: View {
    let symbol: String
    @Environment(\.colorScheme) private var scheme
    private let blue = Color(red: 0.14, green: 0.48, blue: 0.78)
    private let ice = Color(red: 0.74, green: 0.93, blue: 1)
    private let ink = Color(red: 0.075, green: 0.094, blue: 0.14)

    private var letter: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(blue.opacity(0.53)).frame(width: 31, height: 5)
                Capsule().fill(blue.opacity(0.18)).frame(width: 60, height: 4)
                Capsule().fill(blue.opacity(0.18)).frame(width: 48, height: 4)
            }.padding(.top, 4)
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(ink)
                if symbol.isEmpty {
                    MiwaMark().fill(.linearGradient(colors: [ice, .white, ice], startPoint: .leading, endPoint: .trailing))
                } else {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(ice)
                }
            }
            .frame(width: 29, height: 32)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(.white, style: StrokeStyle(lineWidth: 3, dash: [2, 2])))
        }
        .padding(12)
        .frame(width: 125, height: 94, alignment: .top)
        .background(.linearGradient(colors: [.white, ice], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 8))
        .shadow(color: ink.opacity(0.16), radius: 6, y: 2)
        .rotationEffect(.degrees(-7))
    }

    private var envelope: some View {
        ZStack {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 49))
                p.addLine(to: CGPoint(x: 65, y: 4))
                p.addQuadCurve(to: CGPoint(x: 81, y: 4), control: CGPoint(x: 73, y: -2))
                p.addLine(to: CGPoint(x: 146, y: 49))
                p.addLine(to: CGPoint(x: 73, y: 108))
                p.closeSubpath()
            }.fill(.linearGradient(colors: [blue, ink], startPoint: .top, endPoint: .bottom))
            letter.offset(y: -7)
            ZStack {
                Rectangle().fill(.linearGradient(colors: [ice, blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                Path { p in
                    p.move(to: CGPoint(x: 146, y: 0))
                    p.addLine(to: CGPoint(x: 0, y: 95))
                    p.addLine(to: CGPoint(x: 146, y: 95))
                    p.closeSubpath()
                }.fill(.linearGradient(colors: [ice, blue], startPoint: .topTrailing, endPoint: .bottom))
                Path { p in
                    p.move(to: CGPoint(x: -4, y: 95))
                    p.addLine(to: CGPoint(x: 62, y: 48))
                    p.addQuadCurve(to: CGPoint(x: 84, y: 48), control: CGPoint(x: 73, y: 40))
                    p.addLine(to: CGPoint(x: 150, y: 95))
                    p.closeSubpath()
                }
                .fill(.linearGradient(colors: [ice, blue], startPoint: .top, endPoint: .bottom))
                .shadow(color: ink.opacity(0.2), radius: 3, y: -1)
            }
            .frame(width: 146, height: 94)
            .mask {
                Path { p in
                    p.move(to: .zero)
                    p.addLine(to: CGPoint(x: 73, y: 48))
                    p.addLine(to: CGPoint(x: 146, y: 0))
                    p.addLine(to: CGPoint(x: 146, y: 94))
                    p.addLine(to: CGPoint(x: 0, y: 94))
                    p.closeSubpath()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .offset(y: 24)
        }.frame(width: 146, height: 142)
    }

    var body: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 5, y: 111))
                path.addCurve(to: CGPoint(x: 54, y: 86), control1: CGPoint(x: 45, y: 118), control2: CGPoint(x: 77, y: 80))
                path.addCurve(to: CGPoint(x: 90, y: 108), control1: CGPoint(x: 29, y: 95), control2: CGPoint(x: 65, y: 128))
                path.addCurve(to: CGPoint(x: 272, y: 33), control1: CGPoint(x: 139, y: 65), control2: CGPoint(x: 230, y: 99))
            }
            .stroke((scheme == .dark ? ice : blue).opacity(0.56),
                    style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [4, 5]))
            Image(systemName: "paperplane.fill").font(.system(size: 28))
                .foregroundStyle(.linearGradient(colors: [ice, blue], startPoint: .top, endPoint: .bottom))
                .rotationEffect(.degrees(-9)).offset(x: 132, y: -60)
            envelope.shadow(color: blue.opacity(0.2), radius: 12, y: 7)
        }
        .frame(width: 310, height: 164)
        .accessibilityHidden(true)
    }
}

private struct EmptyMailbox: View {
    let props: [String:String]
    let events: ExactNativeEvents

    var body: some View {
        VStack(spacing: 0) {
            MailArtwork(symbol: props["symbol"] ?? "")
            if props["searching"] == "true" {
                SearchActivity(status: props["heading"] ?? "").padding(.top, 20)
            } else {
                Text(props["heading"] ?? "")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .padding(.top, 15)
                Text(props["caption"] ?? "")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .lineSpacing(3).frame(maxWidth: 350).padding(.top, 6)
            }
            if let label = props["button"], !label.isEmpty {
                Button { try? events.event("onaction") } label: {
                    Text(label).fontWeight(.semibold).padding(.horizontal, 10)
                }.controlSize(.large).prominentMailButton()
                    .disabled(props["busy"] == "true").padding(.top, 18)
            }
        }
        .multilineTextAlignment(.center)
        .frame(width: 460, height: 330)
    }
}

final class MailPlaceholder: ExactNativeInstance {
    private let host: NSHostingView<EmptyMailbox>
    override var view: NSView { host }
    init(_ props: [String:String], _ events: ExactNativeEvents) {
        host = NSHostingView(rootView: EmptyMailbox(props: props, events: events))
        super.init(events: events)
    }
    override func setProps(_ props: [String:String]) {
        host.rootView = EmptyMailbox(props: props, events: events)
    }
}
