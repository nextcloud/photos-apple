// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosDomain
import PhotosModel
import SwiftUI

/// What the search tab shows before anything is typed (SPEC §16.2): recent searches, quick filters and what the
/// library knows — people, albums, places, what photos show, tags, cameras and lenses — as cards and chips that start
/// a search with one tap, as Apple Photos does.
struct SearchLanding {
    /// A tappable word that adds a search filter: its name, its icon and the filter it adds.
    struct Chip: Identifiable, Hashable {
        var title: String
        var symbol: String
        var filter: SearchFilter
        var id: String { filter.id }
    }

    /// One group of chips under a heading ("Places", "Cameras").
    struct Section: Identifiable, Hashable {
        var id: String
        var title: String
        var chips: [Chip]
    }

    /// Chips per group on the start screen; the search field finds the rest.
    static let limit = 12
    /// Fewer cameras and lenses: their long names take a line each.
    static let gearLimit = 6

    /// Favorites and Videos: the quick filters at the top.
    static var quick: [Chip] {
        [
            Chip(title: String(localized: "Favorites", bundle: .module), symbol: "heart.fill", filter: .favorites),
            Chip(title: String(localized: "Videos", bundle: .module), symbol: "video.fill", filter: .videos),
        ]
    }

    /// "beach" → "Beach": the words the on-device detectors return are lower case; on a chip it reads as a title.
    static func displayLabel(_ word: String) -> String {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "" }
        return first.uppercased() + trimmed.dropFirst()
    }

    /// What photos show ("Beach", "Dog"), without repeats that differ only in case or accents.
    static func labelChips(_ labels: [String], limit: Int = SearchLanding.limit) -> [Chip] {
        var seen = Set<String>()
        var chips: [Chip] = []
        for word in labels {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard seen.insert(key).inserted else { continue }
            chips.append(Chip(title: displayLabel(trimmed), symbol: "eye", filter: .label(trimmed)))
            if chips.count == limit { break }
        }
        return chips
    }

    /// The chip groups the library's vocabulary makes, in the order the start screen shows them. People are name chips
    /// only when the face cards are not there (`peopleAsChips`); the screen shows them as portraits otherwise.
    static func sections(
        vocabulary: SearchSuggestions.Vocabulary, labels: [String], peopleAsChips: Bool, limit: Int = SearchLanding.limit
    ) -> [Section] {
        var sections: [Section] = []
        if peopleAsChips, !vocabulary.people.isEmpty {
            let chips = vocabulary.people.prefix(limit).map {
                Chip(title: $0, symbol: "person", filter: .person($0))
            }
            sections.append(Section(id: "people", title: String(localized: "People", bundle: .module), chips: chips))
        }
        if !vocabulary.places.isEmpty {
            let chips = vocabulary.places.prefix(limit).map {
                Chip(title: $0, symbol: SearchFilter.place($0).systemImage, filter: .place($0))
            }
            sections.append(Section(id: "places", title: String(localized: "Places", bundle: .module), chips: chips))
        }
        let categories = labelChips(labels, limit: limit)
        if !categories.isEmpty {
            sections.append(
                Section(
                    id: "categories",
                    title: String(
                        localized: "Categories", bundle: .module,
                        comment: "Search start screen: heading of what the photos show, e.g. Beach, Dog."),
                    chips: categories))
        }
        if !vocabulary.tags.isEmpty {
            let chips = vocabulary.tags.prefix(limit).map {
                Chip(title: $0.name, symbol: "tag", filter: .tag(id: $0.id, name: $0.name))
            }
            sections.append(Section(id: "tags", title: String(localized: "Tags", bundle: .module), chips: chips))
        }
        if !vocabulary.cameras.isEmpty {
            let chips = vocabulary.cameras.prefix(min(limit, gearLimit)).map {
                Chip(title: $0, symbol: "camera", filter: .camera($0))
            }
            sections.append(
                Section(
                    id: "cameras",
                    title: String(
                        localized: "Cameras", bundle: .module,
                        comment: "Search start screen: heading of the cameras the photos were taken with."),
                    chips: chips))
        }
        if !vocabulary.lenses.isEmpty {
            let chips = vocabulary.lenses.prefix(min(limit, gearLimit)).map {
                Chip(title: $0, symbol: "camera.aperture", filter: .lens($0))
            }
            sections.append(
                Section(
                    id: "lenses",
                    title: String(
                        localized: "Lenses", bundle: .module,
                        comment: "Search start screen: heading of the lenses the photos were taken with."),
                    chips: chips))
        }
        return sections
    }

    /// What the library knows, as the start screen offers it: the places with the most photos instead of the first of the
    /// alphabet, and no one the user hid on this device (typing their name still finds them).
    static func offered(
        _ vocabulary: SearchSuggestions.Vocabulary, topPlaces: [String], hiddenPeople: Set<String>
    ) -> SearchSuggestions.Vocabulary {
        var offered = vocabulary
        if !topPlaces.isEmpty { offered.places = topPlaces }
        offered.people.removeAll { hiddenPeople.contains($0) }
        return offered
    }

    /// Named people for the portraits row, without the ones hidden on this device: the ones with more photos first.
    static func people(_ people: [Person], hidden: Set<String> = [], limit: Int = 20) -> [Person] {
        Array(
            people.filter { !$0.isUnnamed && !$0.name.isEmpty && !hidden.contains($0.name) }.sorted {
                $0.itemCount != $1.itemCount
                    ? $0.itemCount > $1.itemCount
                    : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }.prefix(limit))
    }

    /// Albums to start a search from: the ones used last in this app, then the most recently changed, as on the Albums
    /// shelf of Collections.
    static func albums(_ albums: [Album], used: [String] = [], limit: Int = 15) -> [Album] {
        RecentAlbums.pick(albums, used: used, limit: limit)
    }

    /// Whether the library has nothing to suggest yet: the start screen then shows the short hint with the two quick
    /// filters instead of mostly empty sections.
    static func isEmpty(
        vocabulary: SearchSuggestions.Vocabulary, labels: [String], albums: [Album], people: [Person], recents: RecentSearches
    ) -> Bool {
        recents.isEmpty && albums.isEmpty && people.isEmpty && labels.isEmpty
            && vocabulary.people.isEmpty && vocabulary.places.isEmpty && vocabulary.tags.isEmpty
            && vocabulary.cameras.isEmpty && vocabulary.lenses.isEmpty
    }
}

/// The search tab's start screen: recent searches, quick filters, people, albums and chip groups of the library's
/// places, categories, tags, cameras and lenses. A tap starts the search with that filter.
struct SearchLandingView: View {
    let vocabulary: SearchSuggestions.Vocabulary
    let albums: [Album]
    let people: [Person]
    let labels: [String]
    let recents: RecentSearches
    @Binding var filters: [SearchFilter]
    let openRecent: ([SearchFilter]) -> Void
    let forgetRecent: ([SearchFilter]) -> Void
    let clearRecents: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var sections: [SearchLanding.Section] {
        SearchLanding.sections(vocabulary: vocabulary, labels: labels, peopleAsChips: people.isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !recents.isEmpty { recentSearches }
                quickFilters
                if !albums.isEmpty { albumRow }
                if !people.isEmpty { peopleRow }
                ForEach(sections) { section in
                    chipSection(section)
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Recent searches

    var recentSearches: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                heading(String(localized: "Recent searches", bundle: .module))
                Spacer(minLength: 8)
                Button(String(localized: "Clear", bundle: .module)) { clearRecents() }
                    .font(.subheadline)
                    .padding(.trailing, 16)
                    .accessibilityLabel(Text("Clear recent searches", bundle: .module))
            }
            VStack(spacing: 0) {
                let entries: [[SearchFilter]] = recents.entries
                ForEach(entries, id: \.self) { (search: [SearchFilter]) in
                    if search != entries.first {
                        Divider().padding(.leading, 32)
                    }
                    recentRow(search)
                }
            }
            .padding(.horizontal, 12)
            .background(.fill.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    func recentRow(_ search: [SearchFilter]) -> some View {
        let title = RecentSearches.title(search)
        return HStack(spacing: 4) {
            Button {
                openRecent(search)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 22)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.body)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 11)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                forgetRecent(search)
            } label: {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "Remove from recent searches: \(title)", bundle: .module,
                    comment: "Search start screen, VoiceOver: removes one search from the list of recent searches."))
        }
    }

    // MARK: Quick filters

    var quickFilters: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(
                String(
                    localized: "Find", bundle: .module,
                    comment: "Search start screen: heading of the quick filters Favorites and Videos."))
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(SearchLanding.quick) { chip in
                    chipButton(chip)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: People and albums

    var cardSide: CGFloat { dynamicTypeSize.isAccessibilitySize ? 150 : 112 }
    var faceSide: CGFloat { dynamicTypeSize.isAccessibilitySize ? 96 : 76 }

    var nameWidth: CGFloat { dynamicTypeSize.isAccessibilitySize ? 150 : faceSide + 16 }

    var albumRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(String(localized: "Albums", bundle: .module))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(albums) { album in
                        albumCard(album)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    func albumCard(_ album: Album) -> some View {
        Button {
            filters.append(.album(id: album.id, title: album.title))
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    AlbumGradientView(name: album.title)
                    LivingAlbumCover(album: album)
                }
                .frame(width: cardSide, height: cardSide)
                .clipShape(.rect(cornerRadius: 12, style: .continuous))
                Text(album.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(Typography.cardTitleLines(dynamicTypeSize))
                    .frame(width: cardSide, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(albumLabel(album))
    }

    func albumLabel(_ album: Album) -> String {
        let sharing: AccessibilityText.Sharing =
            album.publicLink != nil ? .link : album.collaborators.isEmpty ? .none : .people
        return AccessibilityText.album(
            title: album.title, itemCount: album.itemCount, owner: album.kind == .shared ? album.ownerDisplayName ?? album.ownerId : nil,
            location: album.location, sharing: sharing)
    }

    var peopleRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(String(localized: "People", bundle: .module))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(people) { person in
                        personCard(person)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    func personCard(_ person: Person) -> some View {
        Button {
            filters.append(.person(person.name))
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let cover = person.coverFileId {
                        FaceCroppedPreview(fileId: cover, box: person.coverBox)
                    } else {
                        ZStack {
                            Color.secondary.opacity(0.15)
                            Image(systemName: "person.fill")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: faceSide, height: faceSide)
                .clipShape(.circle)
                Text(person.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(Typography.cardTitleLines(dynamicTypeSize))
                    .frame(width: nameWidth)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            AccessibilityText.collection(
                title: person.name, kind: String(localized: "person", bundle: .module), detail: AccessibilityText.photos(person.itemCount)))
    }

    // MARK: Chips

    func heading(_ title: String) -> some View {
        Text(title)
            .font(Typography.sectionTitle)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    func chipSection(_ section: SearchLanding.Section) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(section.title)
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(section.chips) { chip in
                    chipButton(chip)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    func chipButton(_ chip: SearchLanding.Chip) -> some View {
        Button {
            filters.append(chip.filter)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: chip.symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(chip.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(.fill.tertiary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(AccessibilityText.join([SearchChipWording.kind(chip.filter), chip.title])))
    }
}

/// Lays its subviews out left to right and starts a new line when the next one does not fit (the chips of the search
/// start screen, which wrap at any text size).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func size(_ subview: LayoutSubviews.Element, maxWidth: CGFloat) -> CGSize {
        let proposal = maxWidth.isFinite ? ProposedViewSize(width: maxWidth, height: nil) : ProposedViewSize.unspecified
        let size = subview.sizeThatFits(proposal)
        return CGSize(width: min(size.width, maxWidth), height: size.height)
    }

    func rows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = size(subviews[index], maxWidth: maxWidth)
            let added = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if !row.indices.isEmpty, added > maxWidth {
                rows.append(row)
                row = Row(indices: [index], width: size.width, height: size.height)
            } else {
                row.indices.append(index)
                row.width = added
                row.height = max(row.height, size.height)
            }
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = rows(maxWidth: maxWidth, subviews: subviews)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(maxWidth: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = size(subviews[index], maxWidth: bounds.width)
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }
}
