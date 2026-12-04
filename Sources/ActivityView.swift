import SwiftUI

private extension ActivityState {
    var color: Color {
        switch self {
        case .queued: .orange
        case .processing: .jrBlue
        case .completed: .green
        case .failed: .red
        }
    }

    var icon: String {
        switch self {
        case .queued: "clock"
        case .processing: "arrow.clockwise.circle"
        case .completed: "checkmark.circle"
        case .failed: "exclamationmark.circle"
        }
    }
}

struct ActivityButton: View {
    @ObservedObject var activity: ActivityStore
    let open: (ActivityEntry) -> String?
    let retryRepository: (ActivityEntry) async -> String?
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "bell")
                .padding(.trailing, 2)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(activity.counts.badge.color)
                        .overlay { Circle().strokeBorder(Color.jrSurface, lineWidth: 1) }
                        .frame(width: 8, height: 8)
                        .offset(x: 2, y: -1)
                }
        }
        .accessibilityLabel("Notifications")
        .accessibilityValue(statusText)
        .help("Notifications · \(statusText)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ActivityPopover(activity: activity, open: { entry in
                let message = open(entry)
                if message == nil { showing = false }
                return message
            }, retryRepository: retryRepository)
        }
    }

    private var statusText: String {
        let counts = activity.counts
        var parts: [String] = []
        if counts.failed > 0 { parts.append("\(counts.failed) failed") }
        if counts.queued > 0 { parts.append("\(counts.queued) queued") }
        if counts.processing > 0 { parts.append("\(counts.processing) processing") }
        return parts.isEmpty ? "All clear" : parts.joined(separator: ", ")
    }
}

struct ActivityPopover: View {
    @ObservedObject var activity: ActivityStore
    let open: (ActivityEntry) -> String?
    let retryRepository: (ActivityEntry) async -> String?
    @State private var page = 0
    @State private var filter: ActivityState?
    @State private var navigationError: String?

    var body: some View {
        let entries = activity.entries(for: filter)
        let pageSize = ActivityEntry.pageSize
        let lastPage = max(0, (entries.count - 1) / pageSize)
        let currentPage = min(page, lastPage)
        let first = currentPage * pageSize
        let last = min(first + pageSize, entries.count)

        VStack(alignment: .leading, spacing: 12) {
            Text("Notifications").font(.headline).foregroundStyle(Color.jrHeading)
            summary
            if filter == nil, activity.live.count > ActivityEntry.limit {
                Text("Select a status to see all current items.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if entries.isEmpty {
                Text(emptyText)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entries[first..<last]) { item in
                            if item.destination == nil {
                                row(item)
                            } else {
                                Button { navigationError = open(item) } label: { row(item) }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Opens the related item")
                            }
                            if item.state == .failed, case .repository = item.destination, activity.isCurrent(item) {
                                HStack {
                                    Spacer()
                                    Button("Retry") {
                                        filter = nil
                                        page = 0
                                        navigationError = nil
                                        Task { navigationError = await retryRepository(item) }
                                    }
                                    .font(.caption)
                                    .controlSize(.small)
                                    .accessibilityHint("Checks only this repository")
                                }.padding(.bottom, 8)
                            }
                            Divider()
                        }
                    }
                }.id(first).frame(maxHeight: 390)
                HStack {
                    Text("\(first + 1)–\(last) of \(entries.count)")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button { page = currentPage - 1 } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel("Previous page").disabled(currentPage == 0)
                    Button { page = currentPage + 1 } label: { Image(systemName: "chevron.right") }
                        .accessibilityLabel("Next page").disabled(currentPage == lastPage)
                }
            }
            if let navigationError {
                Text(navigationError).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(16)
        .frame(width: 390)
        .onChange(of: lastPage) { _, lastPage in page = min(page, lastPage) }
    }

    private var emptyText: String {
        switch filter {
        case .failed: "No current failures."
        case .queued: "No queued work."
        case .processing: "No work in progress."
        default: "No activity in the last seven days."
        }
    }

    private var summary: some View {
        let counts = activity.counts
        return HStack(spacing: 7) {
            filterButton("All", state: nil)
            if counts.failed > 0 || filter == .failed { filterButton("\(counts.failed) failed", state: .failed) }
            if counts.queued > 0 || filter == .queued { filterButton("\(counts.queued) queued", state: .queued) }
            if counts.processing > 0 || filter == .processing { filterButton("\(counts.processing) processing", state: .processing) }
            if counts == ActivityCounts(), filter == nil {
                Label("All clear", systemImage: ActivityState.completed.icon).font(.caption)
                    .labelStyle(ActivityStatusLabel(color: ActivityState.completed.color))
            }
        }
    }

    private func filterButton(_ text: String, state: ActivityState?) -> some View {
        Button {
            filter = state
            page = 0
            navigationError = nil
        } label: {
            Group {
                if let state {
                    Label(text, systemImage: state.icon)
                        .labelStyle(ActivityStatusLabel(color: state.color))
                } else { Text(text) }
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 5)
            .background(filter == state ? Color.jrBlue.opacity(0.13) : Color.clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(filter == state ? .isSelected : [])
    }

    private func row(_ item: ActivityEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.state.icon).foregroundStyle(item.state.color).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.callout.weight(.medium)).lineLimit(2).help(item.title)
                let state = item.state == .failed && !activity.isCurrent(item) ? "Earlier failure" : item.state.title
                Text("\(state) · \(item.projectName)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let detail = item.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(detail)
                }
            }
            Spacer(minLength: 4)
            Text(item.date, format: .dateTime.month(.abbreviated).day().hour().minute())
                .font(.caption2).foregroundStyle(.secondary).fixedSize()
            if item.destination != nil {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct ActivityStatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(color)
            configuration.title
        }
    }
}
