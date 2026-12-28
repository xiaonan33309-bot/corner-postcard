import SwiftUI

/// The postcards of one calendar month that this person put on the map, newest first.
struct PublishedMonth: Identifiable, Equatable {
    /// The first moment of the month.
    let id: Date
    /// Those shown so far.
    let entries: [SharedMapModel.PublishedEntry]
    /// How many the month has in all.
    let count: Int

    /// The newest `limit` postcards in their months.
    static func group(_ entries: [SharedMapModel.PublishedEntry], limit: Int = .max, calendar: Calendar = .current) -> [PublishedMonth] {
        func month(_ entry: SharedMapModel.PublishedEntry) -> Date {
            calendar.dateInterval(of: .month, for: entry.shared.taken)?.start ?? entry.shared.taken
        }
        let counts = Dictionary(grouping: entries, by: month).mapValues(\.count)
        let shown = Dictionary(grouping: newestFirst(entries).prefix(limit), by: month)
        return shown.keys.sorted(by: >).map { PublishedMonth(id: $0, entries: shown[$0] ?? [], count: counts[$0] ?? 0) }
    }

    static func newestFirst(_ entries: [SharedMapModel.PublishedEntry]) -> [SharedMapModel.PublishedEntry] {
        entries.sorted { ($0.shared.taken, $0.id) > ($1.shared.taken, $1.id) }
    }
}

/// One of the person's postcards on the map: the picture, where, and when, or what is the matter with it.
struct PublishedTile: View {
    let entry: SharedMapModel.PublishedEntry
    /// The card was changed after it went up.
    var outdated = false
    var selecting = false
    var selected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(PostcardFormat.size.width / PostcardFormat.size.height, contentMode: .fit)
                .overlay {
                    SharedPostcardPicture(postcard: entry.shared, size: .card)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .shadow(color: Quiet.ink.opacity(0.14), radius: 7, y: 4)
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Quiet.dusk, lineWidth: 2.5).padding(-3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if selecting { SelectionMark(on: selected).padding(7) }
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.shared.place.isEmpty ? String(localized: "街角") : entry.shared.place)
                    .font(Typeface.kai(14)).foregroundStyle(Quiet.ink)
                    .lineLimit(1).truncationMode(.tail)
                note.font(Quiet.body(11).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .animation(Motion.press, value: selected)
    }

    @ViewBuilder private var note: some View {
        if entry.shared.removed == true {
            Text("被举报，已撤下").foregroundStyle(Quiet.postmark)
        } else if outdated {
            Text("地图上还是旧版").foregroundStyle(Quiet.dusk)
        } else {
            Text(verbatim: PostcardFormat.dotted(entry.shared.taken)).foregroundStyle(Quiet.secondary)
        }
    }
}

/// Every postcard this person put on the map, two in a row under their months, a page at a time: scrolling down
/// brings the next ones. A tap opens one (swipe for the next; 分享 and 撤回 are there), and 选择 takes several off the map together.
struct PublishedPage: View {
    @EnvironmentObject private var map: SharedMapModel
    let isOutdated: (SharedMapModel.PublishedEntry) -> Bool
    let open: (SharedMapModel.PublishedEntry) -> Void
    let withdraw: ([SharedMapModel.PublishedEntry]) -> Void
    let close: () -> Void
    /// How many are shown; more come when the last of them scroll into view.
    @State private var limit = Self.pageSize
    private static let pageSize = 20
    @State private var selecting = false
    @State private var selected: Set<String> = []

    /// Only what is still there: a postcard taken off the map is no longer chosen either.
    private var chosen: [SharedMapModel.PublishedEntry] { map.published.filter { selected.contains($0.id) } }

    var body: some View {
        let months = PublishedMonth.group(map.published, limit: limit)
        let last = Set(months.flatMap(\.entries).suffix(4).map(\.id))
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("我分享到地图的").font(Quiet.title(28)).foregroundStyle(Quiet.ink)
                    .lineLimit(1).minimumScaleFactor(0.7).padding(.top, 6)
                Text("\(map.published.count) 张").font(Quiet.body(13)).foregroundStyle(Quiet.secondary)
                    .padding(.top, 6)
                    .accessibilityIdentifier("published-count")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 22) {
                    ForEach(months) { month in
                        Section {
                            ForEach(month.entries) { entry in
                                tile(entry).onAppear { if last.contains(entry.id) { showMore() } }
                            }
                        } header: {
                            header(month)
                        }
                    }
                }
                .padding(.top, 20)
                if limit < map.published.count {
                    ProgressView().tint(Quiet.faint).frame(maxWidth: .infinity).padding(.top, 24)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                WayOut.back("我的", action: close).accessibilityIdentifier("published-close")
                Spacer(minLength: 8)
                WayOut(title: selecting ? "取消" : "选择", systemImage: selecting ? "xmark" : "checkmark.circle") {
                    withAnimation(Motion.settle) {
                        selecting.toggle()
                        selected = []
                    }
                }
                .accessibilityIdentifier("published-select")
            }
            .padding(.horizontal, 20)
            .padding(.top, 20).padding(.bottom, 10)
            .background(Quiet.mist.opacity(0.96))
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if selecting { bar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .background(Quiet.mist.ignoresSafeArea())
        .sensoryFeedback(.selection, trigger: selected)
        .onChange(of: map.published.map(\.id)) { old, live in
            guard live.count < old.count else { return }
            withAnimation(Motion.settle) {
                selecting = false
                selected = []
            }
            if live.isEmpty { close() }
        }
    }

    private func showMore() {
        guard limit < map.published.count else { return }
        limit += Self.pageSize
    }

    private func header(_ month: PublishedMonth) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(month.id, format: .dateTime.year().month()).font(Quiet.body(15, weight: .medium)).foregroundStyle(Quiet.ink)
            Spacer()
            Text("\(month.count) 张").font(Quiet.body(12)).foregroundStyle(Quiet.secondary)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func tile(_ entry: SharedMapModel.PublishedEntry) -> some View {
        let on = selected.contains(entry.id)
        return Button {
            guard selecting else { return open(entry) }
            if on { selected.remove(entry.id) } else { selected.insert(entry.id) }
        } label: {
            PublishedTile(entry: entry, outdated: isOutdated(entry), selecting: selecting, selected: on)
        }
        .buttonStyle(PressableStyle(scale: 0.98))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("published-card")
    }

    private var bar: some View {
        let all = !map.published.isEmpty && chosen.count == map.published.count
        return VStack(spacing: 12) {
            Text("已选 \(chosen.count) 张").font(Quiet.body(13)).foregroundStyle(Quiet.secondary).lineLimit(1)
            HStack(spacing: 12) {
                GhostButton(title: all ? "全不选" : "全选", tall: true) { selected = all ? [] : Set(map.published.map(\.id)) }
                    .accessibilityIdentifier("published-select-all")
                DuskButton(title: "撤回", systemImage: "arrow.uturn.backward", enabled: !chosen.isEmpty) { withdraw(chosen) }
                    .accessibilityIdentifier("published-withdraw-chosen")
            }
        }
        .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 10)
        .background(Quiet.card.shadow(.drop(color: Quiet.ink.opacity(0.08), radius: 14, y: -4)), ignoresSafeAreaEdges: .bottom)
    }
}
