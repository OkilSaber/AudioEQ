import AudioEQCore
import SwiftUI

struct EQEditorView: View {
    @Environment(AppState.self) private var state
    let profile: EQProfile
    @State private var selectedBand: UUID?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    private var isFlat: Bool { profile.id == EQProfile.flatID }
    private var isActive: Bool { profile.id == state.currentProfile.id }

    private func edit(_ change: (inout EQProfile) -> Void) {
        var p = profile
        change(&p)
        state.updateProfile(p)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                EQCurveView(profile: profile, selectedBand: $selectedBand, editable: !isFlat) { state.updateProfile($0) }
                    .frame(height: 270)
                if isFlat {
                    flatNotice
                } else {
                    BandTable(profile: profile, selectedBand: $selectedBand, onChange: { state.updateProfile($0) })
                }
            }
            .padding(20)
        }
        .navigationTitle(profile.name)
        .onChange(of: profile.id) { _, _ in selectedBand = nil }
        .onAppear { state.editingProfileID = profile.id }
        .alert("Renommer le profil", isPresented: $renaming) {
            TextField("Nom", text: $newName)
            Button("Renommer") { edit { $0.name = newName } }
            Button("Annuler", role: .cancel) {}
        }
        .confirmationDialog("Supprimer le profil « \(profile.name) » ?", isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) {
                state.deleteProfile(profile.id)
                state.settingsSelection = .profile(state.currentProfile.id)
            }
        } message: {
            Text("Les sorties qui l'utilisent repasseront sur le profil par défaut.")
        }
    }

    // MARK: Header

    private var usage: String {
        let names = state.config.devices.values
            .filter { $0.hasOutput && ($0.profileID ?? state.config.defaultProfileID) == profile.id }
            .map(\.name).sorted()
        return names.isEmpty ? "Attribué à aucune sortie" : "Utilisé par " + ListFormatter.localizedString(byJoining: names)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name).font(.title2.weight(.semibold))
                Text(usage).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            if let out = state.currentOutput {
                if isActive {
                    Label("En écoute sur \(out.outputDisplayName)", systemImage: "speaker.wave.2.fill")
                        .font(.callout)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Button("Utiliser sur \(out.outputDisplayName)") { state.assignProfile(profile.id, toOutputKey: out.outputKey) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Menu {
                Button("Renommer…") { newName = profile.name; renaming = true }.disabled(isFlat)
                Button("Dupliquer") { duplicate() }
                Divider()
                Button("Supprimer…", role: .destructive) { confirmDelete = true }.disabled(isFlat)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Plus d'actions")
        }
    }

    private var flatNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
            Text("« Plat » laisse le son tel quel et ne se modifie pas.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Dupliquer pour modifier") { duplicate() }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
    }

    private func duplicate() {
        var copy = profile
        copy.id = UUID()
        copy.name = isFlat ? "Nouveau profil" : profile.name + " (copie)"
        copy.bands = copy.bands.map { var b = $0; b.id = UUID(); return b }
        let p = state.addProfile(copy)
        state.settingsSelection = .profile(p.id)
    }
}

// MARK: - Curve

struct EQCurveView: View {
    let profile: EQProfile
    @Binding var selectedBand: UUID?
    let editable: Bool
    let onChange: (EQProfile) -> Void

    static let rangeDB = 15.0
    private let axisHeight: CGFloat = 18

    private func db(for y: CGFloat, height: CGFloat) -> Double {
        (0.5 - Double(y / height)) * 2 * Self.rangeDB
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height - axisHeight
            VStack(spacing: 0) {
                ZStack {
                    Canvas { ctx, size in
                        let r = Self.rangeDB
                        for f in [30.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000] {
                            let gx = EQScale.x(f, size.width)
                            ctx.stroke(Path { $0.move(to: .init(x: gx, y: 0)); $0.addLine(to: .init(x: gx, y: size.height)) },
                                       with: .color(.secondary.opacity(0.12)))
                        }
                        for d in stride(from: -12.0, through: 12, by: 6) {
                            let gy = EQScale.y(d, size.height, range: r)
                            ctx.stroke(Path { $0.move(to: .init(x: 0, y: gy)); $0.addLine(to: .init(x: size.width, y: gy)) },
                                       with: .color(.secondary.opacity(d == 0 ? 0.35 : 0.12)))
                            ctx.draw(Text(d > 0 ? "+\(Int(d))" : "\(Int(d))").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary),
                                     at: .init(x: 6, y: gy - 7), anchor: .leading)
                        }
                        let curve = EQScale.curve(profile, size: size, range: r)
                        ctx.fill(EQScale.filled(curve, size: size, range: r),
                                 with: .linearGradient(Gradient(colors: [.accentColor.opacity(0.28), .accentColor.opacity(0.04)]),
                                                       startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                        ctx.stroke(curve, with: .color(.accentColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }

                    ForEach(Array(profile.bands.enumerated()), id: \.element.id) { index, band in
                        handle(index: index, band: band, width: w, height: h)
                    }
                }
                .frame(height: h)
                .clipped()

                // Frequency axis
                Canvas { ctx, size in
                    for f in [30.0, 50, 100, 200, 500, 1000, 2000, 5000, 10000] {
                        ctx.draw(Text(f >= 1000 ? "\(Int(f / 1000)) k" : "\(Int(f))").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary),
                                 at: .init(x: EQScale.x(f, size.width), y: size.height / 2))
                    }
                }
                .frame(height: axisHeight)
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onScrollWheel { delta in
                guard editable, let sel = selectedBand, let i = profile.bands.firstIndex(where: { $0.id == sel }) else { return }
                var p = profile
                p.bands[i].q = max(0.1, min(10, (p.bands[i].q * pow(1.02, delta) * 100).rounded() / 100))
                onChange(p)
            }
        }
    }

    private func handle(index: Int, band: EQBand, width w: CGFloat, height h: CGFloat) -> some View {
        let selected = band.id == selectedBand
        let handleDB = band.type.hasGain ? band.gain : 0
        return Text("\(index + 1)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(selected ? Color.white : (band.enabled ? Color.primary : Color.secondary))
            .frame(width: 20, height: 20)
            .background(Circle().fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.background)))
            .overlay(Circle().strokeBorder(band.enabled ? Color.accentColor : Color.secondary.opacity(0.5), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.25), radius: selected ? 3 : 1, y: 1)
            .scaleEffect(selected ? 1.15 : 1)
            .position(x: EQScale.x(band.frequency, w), y: EQScale.y(handleDB, h, range: Self.rangeDB))
            .help("\(band.type.label) · \(Int(band.frequency)) Hz\(band.type.hasGain ? String(format: " · %+.1f dB", band.gain) : "") · Q \(String(format: "%.2f", band.q))")
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard editable else { return }
                selectedBand = band.id
                var p = profile
                p.bands[index].frequency = EQScale.f(g.location.x, w).rounded()
                if band.type.hasGain {
                    p.bands[index].gain = (max(-Self.rangeDB, min(Self.rangeDB, db(for: g.location.y, height: h))) * 10).rounded() / 10
                }
                onChange(p)
            })
    }
}

// MARK: - Band table

struct BandTable: View {
    @Environment(AppState.self) private var state
    let profile: EQProfile
    @Binding var selectedBand: UUID?
    let onChange: (EQProfile) -> Void

    private enum Col {
        static let toggle: CGFloat = 22, index: CGFloat = 22, type: CGFloat = 150, freq: CGFloat = 96, gain: CGFloat = 86, q: CGFloat = 70
    }

    private func edit(_ change: (inout EQProfile) -> Void) {
        var p = profile
        change(&p)
        onChange(p)
    }

    var body: some View {
        VStack(spacing: 0) {
            preamp
            Divider()
            columnHeader
            VStack(spacing: 2) {
                ForEach(Array(profile.bands.enumerated()), id: \.element.id) { index, band in
                    row(index: index, band: band)
                }
            }
            .padding(.bottom, 6)
            Divider()
            HStack {
                Button { edit { $0.bands.append(EQBand(frequency: 1000)) } } label: {
                    Label("Ajouter une bande", systemImage: "plus")
                }
                .disabled(profile.bands.count >= EQProfile.maxBands)
                Spacer()
                Text("Glisse un point sur la courbe ; molette dessus pour la largeur (Q).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6)))
    }

    private var preamp: some View {
        HStack(spacing: 10) {
            Text("Préampli").frame(width: Col.toggle + Col.index + 8 + 60, alignment: .leading)
            Slider(value: Binding(get: { profile.preamp }, set: { v in edit { $0.preamp = (v * 10).rounded() / 10 } }), in: -24...12)
                .controlSize(.small)
                .frame(maxWidth: 260)
            Text(dbString(profile.preamp)).monospacedDigit().frame(width: 64, alignment: .trailing)
            Button("Auto") { edit { $0.preamp = ($0.suggestedPreamp() * 10).rounded() / 10 } }
                .controlSize(.small)
                .help("Baisse le préampli juste assez pour que le boost le plus fort ne sature pas")
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var columnHeader: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: Col.toggle)
            Text("#").frame(width: Col.index)
            Text("Type").frame(width: Col.type, alignment: .leading)
            Text("Fréquence").frame(width: Col.freq, alignment: .leading)
            Text("Gain").frame(width: Col.gain, alignment: .leading)
            Text("Q").frame(width: Col.q, alignment: .leading)
            Spacer()
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private func binding<T>(_ index: Int, _ kp: WritableKeyPath<EQBand, T>) -> Binding<T> {
        Binding(get: { profile.bands[index][keyPath: kp] }, set: { v in edit { $0.bands[index][keyPath: kp] = v } })
    }

    private func row(index: Int, band: EQBand) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: binding(index, \.enabled)).labelsHidden().frame(width: Col.toggle)
            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: Col.index)
            Picker("", selection: binding(index, \.type)) {
                ForEach(FilterType.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .frame(width: Col.type)
            number(binding(index, \.frequency), range: 20...20000, digits: 0, unit: "Hz").frame(width: Col.freq, alignment: .leading)
            number(binding(index, \.gain), range: -24...24, digits: 1, unit: "dB").frame(width: Col.gain, alignment: .leading)
                .disabled(!band.type.hasGain)
                .opacity(band.type.hasGain ? 1 : 0.4)
            number(binding(index, \.q), range: 0.1...10, digits: 2, unit: nil).frame(width: Col.q, alignment: .leading)
            Spacer()
            Button { edit { $0.bands.remove(at: index) } } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Supprimer la bande")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(band.id == selectedBand ? Color.accentColor.opacity(0.14) : .clear)
            .padding(.horizontal, 4))
        .opacity(band.enabled ? 1 : 0.55)
        .contentShape(Rectangle())
        .onTapGesture { selectedBand = band.id }
    }

    private func number(_ value: Binding<Double>, range: ClosedRange<Double>, digits: Int, unit: String?) -> some View {
        HStack(spacing: 4) {
            TextField("", value: Binding(get: { value.wrappedValue },
                                         set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number.precision(.fractionLength(digits)))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
                .frame(width: unit == nil ? 60 : 62)
            if let unit { Text(unit).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Scroll wheel support

private struct ScrollWheelModifier: ViewModifier {
    let action: (Double) -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside, monitor == nil {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                        action(Double(event.scrollingDeltaY))
                        return nil
                    }
                } else if !inside, let m = monitor {
                    NSEvent.removeMonitor(m)
                    monitor = nil
                }
            }
    }
}

extension View {
    func onScrollWheel(_ action: @escaping (Double) -> Void) -> some View { modifier(ScrollWheelModifier(action: action)) }
}
