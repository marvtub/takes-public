import SwiftUI
import UniformTypeIdentifiers

/// Home and Plan use the same check-in. Only an increase while it's on screen plays a reward.
struct BasecampView: View {
    let camp: Basecamp
    var library: Library?
    var mascot: NSImage? = Mascot.image
    var home = false
    var calendar: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var still
    @AppStorage(CampAssets.soundKey) private var sound = true
    @State private var choosing = false
    @State private var stamped = false
    @State private var jumping = false
    @State private var celebrating = false
    @State private var lastStep = false
    @State private var reward: Task<Void, Never>?
    @State private var saveError: String?

    var body: some View {
        VStack(spacing: home ? 8 : 26) {
            if !home {
                HStack {
                    Label("Basecamp", systemImage: "mountain.2.fill").font(Theme.display(18))
                    Spacer()
                    soundButton
                    if let calendar { Button("Calendar", action: calendar).buttonStyle(BracketButtonStyle()) }
                }
            }
            if let r = camp.round, !choosing, !stamped {
                TimelineView(.everyMinute) { tick in
                    checkIn(r, now: tick.date)
                }
            } else if !home {
                CampPicker(mascot: mascot, stamped: stamped, previous: camp.round, commit: { goal, period in
                    clearReward()
                    camp.commit(goal, period)
                    choosing = false
                    stamped = true
                    CampAssets.play("stamp")
                    reward = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.05))
                        guard !Task.isCancelled else { return }
                        withAnimation(still ? nil : Theme.motion) { stamped = false }
                    }
                })
                if choosing { Button("Keep my current round") { choosing = false }.buttonStyle(BracketButtonStyle()) }
            }
        }
        .foregroundStyle(Theme.ink).frame(maxWidth: .infinity)
        .onChange(of: camp.round) { old, new in
            guard let old, let new, old.start == new.start else { return }
            if new.count > old.count { play(new) }
            if new.count < old.count { clearReward(); CampAssets.stop() }
        }
        .onChange(of: publications, initial: true) { _, dates in camp.sync(dates) }
        .onDisappear { clearReward(); stamped = false }
    }

    private var publications: [Date] {
        guard let r = camp.round, let library, r.automatic < r.goal else { return [] }
        return r.publications(library.grouped, now: .now)
    }

    private var soundButton: some View {
        Button {
            sound.toggle()
            if !sound { CampAssets.stop() }
        } label: {
            Image(systemName: sound ? "speaker.wave.2" : "speaker.slash").frame(width: 26, height: 26)
        }.buttonStyle(.plain).foregroundStyle(Theme.muted)
            .help(sound ? "Mute Basecamp" : "Turn on Basecamp sounds")
            .accessibilityLabel(sound ? "Mute Basecamp" : "Turn on Basecamp sounds")
    }

    private func clearReward() {
        reward?.cancel()
        jumping = false
        lastStep = false
        celebrating = false
    }

    private func play(_ r: CampRound) {
        clearReward()
        let step = min(4, (r.count - 1) * 5 / max(1, r.goal - 1))
        CampAssets.play("step\(step)")
        if !still {
            lastStep = r.won
            withAnimation(.easeOut(duration: 0.16)) { jumping = true }
        }
        reward = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled else { return }
            withAnimation(still ? nil : Theme.spring) { jumping = false }
            guard r.won else { return }
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled else { return }
            CampAssets.play("summit")
            guard !still else { return }
            withAnimation(Theme.spring) { lastStep = false; celebrating = true }
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled { celebrating = false }
        }
    }

    private func checkIn(_ r: CampRound, now: Date) -> some View {
        let closed = r.ended(now) && !lastStep
        let summit = r.won && !lastStep
        return VStack(spacing: 0) {
            if summit {
                CampLandscape(round: r, mascot: mascot, height: home ? 102 : 218)
                    .overlay(alignment: .leading) {
                        CampPatch(round: r).frame(width: home ? 88 : 164).padding(.leading, home ? 18 : 30)
                            .scaleEffect(celebrating ? 1.09 : 1).rotationEffect(.degrees(celebrating ? -6 : 0))
                    }
            } else {
                Mascot(size: home ? 68 : 108, artwork: mascot)
                    .offset(y: jumping ? -19 : 6).rotationEffect(.degrees(jumping ? -10 : 0))
                    .overlay(alignment: .trailing) {
                        if jumping { Text("+1").font(Theme.display(24)).foregroundStyle(Theme.live).offset(x: 38, y: -16) }
                    }
                    .padding(.top, home ? 4 : 28)
            }
            VStack(alignment: .leading, spacing: home ? 9 : 15) {
                HStack {
                    Text(r.won ? "SUMMIT  ·  \(r.dates.uppercased())" : closed ? "ROUND COMPLETE" : r.dates.uppercased())
                        .font(Theme.mono(11, .semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    if r.manual > 0 {
                        Button("Undo") { camp.undo() }.buttonStyle(.plain).foregroundStyle(Theme.accentInk)
                            .help("Undo your last manual check-in")
                    }
                    if home { soundButton }
                }
                Text(summit ? "You did it." : closed ? (r.count == 0 ? "A fresh start?" : r.progress) : r.goal == 1 && !lastStep ? "Your next post" : r.progress)
                    .font(Theme.display(home ? 24 : 32)).lineLimit(1).minimumScaleFactor(0.7)
                Text(message(r, closed: closed)).font(Theme.sans(home ? 12 : 14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if !closed {
                    CampMeter(count: r.count, goal: r.goal)
                    Button { camp.log() } label: {
                        Label(lastStep ? "Goal reached" : "I posted", systemImage: lastStep ? "checkmark" : "plus").font(Theme.sans(15, .semibold))
                            .frame(maxWidth: .infinity, minHeight: 40).background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).foregroundStyle(Theme.accentInk).disabled(lastStep).help("Add one post Takes doesn’t know about")
                    if !home {
                        HStack {
                            Text("\(r.automatic) from Takes · \(r.manual) added by you").foregroundStyle(Theme.muted)
                            Spacer()
                            Button("Change goal") { choosing = true }.buttonStyle(BracketButtonStyle())
                        }
                    }
                } else {
                    HStack {
                        if r.won {
                            Button("Save patch") { save(r) }.buttonStyle(AccentButtonStyle(kind: .accent))
                        }
                        if !home { Button("New goal") { choosing = true }.buttonStyle(BracketButtonStyle()) }
                        Spacer(minLength: 0)
                        if !r.dismissed { Button("Done") { camp.dismiss() }.buttonStyle(BracketButtonStyle()) }
                    }
                    if let saveError { Text(saveError).foregroundStyle(Theme.danger) }
                }
            }
            .font(Theme.sans(12, .medium)).padding(home ? 16 : 24)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18))
            .padding(.top, summit ? -10 : 0)
        }
        .frame(maxWidth: home ? 380 : 460)
        .background(summit ? Theme.raised : Theme.accentSoft)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.border))
        .overlay { if celebrating { Confetti().allowsHitTesting(false) } }
    }

    private func message(_ r: CampRound, closed: Bool) -> String {
        if r.won { return "\(r.posts). \(r.period.title). You kept your promise." }
        if closed { return "This round is over. Start again whenever you’re ready." }
        if r.count == 0 { return "Post anywhere. Takes counts known posts. Add the rest here." }
        let remaining = r.goal - r.count
        let when = r.period == .today ? " today" : r.period == .open ? " at your pace" : " by \(r.dates.components(separatedBy: " – ").last ?? r.dates)"
        return "\(remaining) more\(when). Add only posts made outside Takes."
    }

    private func save(_ r: CampRound) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.svg]
        panel.nameFieldStringValue = "Basecamp · \(r.posts) · \(r.dates).svg"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let svg = try String(contentsOf: CampAssets.directory.appending(path: "patch.svg"), encoding: .utf8)
                try r.svg(svg).write(to: url, atomically: true, encoding: .utf8)
                saveError = nil
                ConsistencyStore.say("Saved the Basecamp patch for \(r.posts).")
            } catch { saveError = error.localizedDescription }
        }
    }
}

private struct CampPicker: View {
    let mascot: NSImage?
    let stamped: Bool
    let previous: CampRound?
    let commit: (Int, CampRound.Period) -> Void
    @State private var quantity = "1"
    @State private var period = CampRound.Period.open
    @Environment(\.accessibilityReduceMotion) private var still
    private let presets: [(String, Int, CampRound.Period)] = [
        ("My next post", 1, .open), ("1 a week", 1, .week), ("4 in 2 weeks", 4, .fortnight),
        ("1 a day", 1, .today), ("3 a day", 3, .today)]
    private var valid: Int? { Int(quantity).flatMap { (1...999).contains($0) ? $0 : nil } }

    var body: some View {
        let r = CampRound(valid ?? 1, period)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 42) { choices().frame(width: 350); pass(r).frame(width: 338) }
            VStack(spacing: 14) { choices(compact: true); pass(r, compact: true) }.frame(maxWidth: 350)
        }
        .disabled(stamped)
        .onAppear {
            if let previous { quantity = String(previous.goal); period = previous.period }
        }
    }

    private func choices(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 18) {
            Text("Pick your pace.").font(Theme.display(compact ? 28 : 36))
            Text(compact ? "Post anywhere. Check in for posts outside Takes." : "Post anywhere. Takes counts the posts it knows about. Check in here for the rest.")
                .font(Theme.sans(compact ? 13 : 15)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                HStack { preset(0); preset(1) }
                HStack { preset(2); preset(3); preset(4) }
            }
            HStack(spacing: 8) {
                Button { quantity = String(max(1, (valid ?? 1) - 1)) } label: { Image(systemName: "minus").frame(width: 26, height: 30) }.accessibilityLabel("One fewer post")
                TextField("1", text: $quantity).textFieldStyle(.plain).multilineTextAlignment(.center)
                    .frame(width: 38).accessibilityLabel("Number of posts")
                Button { quantity = String(min(999, (valid ?? 0) + 1)) } label: { Image(systemName: "plus").frame(width: 26, height: 30) }.accessibilityLabel("One more post")
                Text(valid == 1 ? "post" : "posts").foregroundStyle(Theme.muted)
                if valid == nil { Text("Enter 1–999").foregroundStyle(Theme.danger) }
            }.buttonStyle(.plain).font(Theme.sans(14, .semibold)).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border))
            TakesSwitch(selection: $period, options: [(.open, "Anytime"), (.today, "Today"), (.week, "7 days"), (.fortnight, "14 days")])
            Text(previous.map { !$0.ended(.now) } == true ? "Committing starts a new round and replaces your current progress." : "One round. Nothing renews or posts automatically.")
                .font(Theme.sans(12)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func preset(_ i: Int) -> some View {
        let (label, n, unit) = presets[i]
        let on = valid == n && period == unit
        return Button { quantity = String(n); period = unit } label: {
            Text(label).font(Theme.sans(12, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? Theme.accentInk : Theme.ink).padding(.horizontal, 12).frame(height: 34)
                .background(on ? Theme.accentSoft : Theme.raised, in: Capsule())
                .overlay(Capsule().stroke(on ? Theme.accent : Theme.border))
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func pass(_ r: CampRound, compact: Bool = false) -> some View {
        let green = Color(nsColor: NSColor(hex: 0x166657))
        return VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            if !compact {
                HStack {
                    Label("BASECAMP", systemImage: "mountain.2")
                    Spacer()
                    Text(r.dates.uppercased())
                }.font(Theme.mono(11, .semibold))
            }
            CampLandscape(round: r, mascot: mascot, height: compact ? 94 : 154).clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                if compact {
                    Text("\(r.posts) · \(period.title)").font(Theme.display(19))
                } else {
                    Text("\(r.posts).\n\(period.title).").font(Theme.display(27))
                    Text(period == .open ? "Whenever you’re ready." : "Any platform counts.").font(Theme.sans(14))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                if stamped {
                    VStack(spacing: 2) {
                        Text("BASECAMP").font(Theme.mono(8, .bold))
                        Text("I’M IN").font(Theme.display(20))
                        Text(r.start.formatted(.dateTime.month(.abbreviated).day()).uppercased()).font(Theme.mono(9))
                    }.frame(width: 86, height: 86).background(Color(nsColor: NSColor(hex: 0xFFF9E6)), in: Circle())
                        .overlay(Circle().stroke(lineWidth: 2)).overlay(Circle().inset(by: 5).stroke(style: StrokeStyle(dash: [2, 2])))
                        .foregroundStyle(Color(nsColor: NSColor(hex: 0xCE4C24))).rotationEffect(.degrees(13)).offset(y: compact ? -92 : -36)
                        .transition(still ? .identity : .scale(scale: 2.4).combined(with: .opacity))
                }
            }.animation(still ? nil : .spring(duration: 0.32, bounce: 0.32), value: stamped)
            Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 5])).frame(height: 1).opacity(0.25)
            Button { if let valid { commit(valid, period) } } label: {
                Text(stamped ? "✓  You’re in" : "I’m in for \(r.posts)").font(Theme.sans(16, .bold))
                    .foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 46)
                    .background(green, in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).disabled(valid == nil).opacity(valid == nil ? 0.5 : 1)
        }
        .foregroundStyle(Color(nsColor: NSColor(hex: 0x153E38))).padding(compact ? 12 : 18)
        .background(Color(nsColor: NSColor(hex: 0xFFFEF6)), in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.14), radius: 11, y: 6).rotationEffect(.degrees(-2))
    }
}

private struct CampMeter: View {
    let count: Int
    let goal: Int
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<(goal > 10 ? 1 : goal), id: \.self) { i in
                GeometryReader { geo in
                    let fraction = goal > 10 ? CGFloat(count) / CGFloat(goal) : (i < count ? 1.0 : 0.0)
                    Capsule().fill(Theme.border).overlay(alignment: .leading) {
                        Capsule().fill(Theme.live).frame(width: geo.size.width * fraction)
                    }
                }
            }
        }.frame(height: 9).animation(still ? nil : .easeOut(duration: 0.38), value: count)
    }
}

private struct CampPatch: View {
    let round: CampRound
    var body: some View {
        if let patch = CampAssets.patch {
            Image(nsImage: patch).resizable().scaledToFit().overlay {
                GeometryReader { g in
                    let w = g.size.width
                    Text(round.posts.uppercased()).font(.system(size: w * 0.084, weight: .black))
                        .foregroundStyle(Color(nsColor: NSColor(hex: 0x18384A))).position(x: w * 0.5, y: w * 0.68)
                    Text(round.period.patch).font(.system(size: w * 0.043, weight: .bold))
                        .foregroundStyle(.white).position(x: w * 0.5, y: w * 0.88)
                }
            }.shadow(color: .black.opacity(0.22), radius: 5, y: 4)
        }
    }
}

private struct CampLandscape: View {
    let round: CampRound
    let mascot: NSImage?
    let height: CGFloat
    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            if let image = round.won ? CampAssets.sunset : CampAssets.day {
                Image(nsImage: image).resizable().frame(width: w, height: height)
            }
            if !round.won {
                let points: [(CGFloat, CGFloat)] = [(0.51, 0.74), (0.45, 0.55), (0.74, 0.47), (0.69, 0.32)]
                let steps = round.goal > 4 ? 1 : round.goal
                ForEach(0..<steps, id: \.self) { i in
                    let pt = points[4 * (i + 1) / steps - 1]
                    Text(round.goal > 4 ? "•" : "\(i + 1)").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(i == 0 ? Color.white : .black).frame(width: 17, height: 17)
                        .background(i == 0 ? Color.blue : .white, in: Circle()).overlay(Circle().stroke(.white))
                        .position(x: w * pt.0, y: height * pt.1)
                }
            }
            Mascot(size: min(60, height * 0.36), artwork: mascot)
                .position(x: w * (round.won ? 0.60 : 0.20), y: height * (round.won ? 0.30 : 0.74))
        }.frame(height: height).accessibilityHidden(true)
    }
}
