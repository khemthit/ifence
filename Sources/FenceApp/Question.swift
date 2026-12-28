import FenceCore
import SwiftUI

/// Comes down over the list when a tick was changed. The user reads here what that means, and nothing happens before the button.
struct Question: View {
    @ObservedObject var plan: Plan
    /// See `FolderPage`.
    let isReady: Bool
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        let offered = plan.offered, back = plan.returns.map(\.item), all = offered + back
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(plan.question).font(.title3.bold()).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                if !all.isEmpty {
                    Text(all.count > 1 ? Plan.total(all) : "\(sizeText(all[0].size)), in \(shownPath((all[0].path as NSString).deletingLastPathComponent))").foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            }
            ForEach(plan.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            choice
            if all.count > 1 {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(offered, id: \.path) { item in
                            Toggle(isOn: Binding(get: { plan.isOn(item) }, set: { plan.set(item, isOn: $0) })) { line(item) }.toggleStyle(.checkbox).disabled(!plan.canSet(item))
                        }
                        ForEach(back, id: \.path) { line($0, offered.isEmpty ? nil : "goes back to iCloud") }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 5)
                }
                .frame(height: min(CGFloat(all.count), 7.5) * 26 + 10).background(Ground())
            }
            Alternative(plan: plan)
            Consequence(plan: plan)
            if let message = plan.message { Label { Text(message).fixedSize(horizontal: false, vertical: true) } icon: { StatusSign(sign: .warns) } }
            HStack(spacing: 10) {
                Spacer()
                if plan.isBusy { ProgressView().controlSize(.small).accessibilityLabel("Working") }
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                // Return should not remove anything by accident. And where something else may be meant, nothing is recommended.
                let button = Button(plan.action, action: confirm).disabled(!plan.canConfirm || !isReady)
                if plan.isUnclear { button } else { button.buttonStyle(.borderedProminent).keyboardShortcut(plan.leaving.isEmpty ? .defaultAction : nil) }
            }
            .controlSize(.large).padding(.top, 4)
        }
        .disabled(plan.isApplying).padding(20).frame(width: 460)
    }

    /// Several things that were chosen at once are meant one by one.
    @ViewBuilder private var choice: some View {
        let rows = plan.changed.filter { plan.chosen(for: $0) != nil }
        if rows.count == 1, let row = rows.first, let all = plan.chosen(for: row)?.all, let every = RuleMeaning(all) {
            Picker("Which", selection: Binding(get: { row.entry.rules == [all] }, set: { plan.set(row, isEverywhere: $0) })) {
                Text("Only this one").tag(false)
                Text("\(every.isFolder ? "Every folder" : "Everything") named “\(every.name)”, also new ones").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
        }
    }

    private func line(_ item: Item, _ fate: String? = nil) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let fate { Text(fate).foregroundStyle(.secondary) }
            Text(sizeText(item.size)).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(height: 26).contentShape(Rectangle()).help(shownPath(item.path))
    }
}

/// Whoever chooses a folder with projects may only mean what fills iCloud in there.
struct Alternative: View {
    @ObservedObject var plan: Plan

    var body: some View {
        if let (title, words) = plan.alternative { Way(sign: "shippingbox", title: title, words: words) { plan.keepMadeOut() }.padding(.vertical, 5).background(Ground()) }
    }
}

/// What a button does, beside it. The first sentence is the one that counts.
struct Consequence: View {
    @ObservedObject var plan: Plan

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array((plan.isUpToDate ? plan.consequence : ["One moment…"]).enumerated()), id: \.offset) { number, words in
                Text(words).font(number == 0 ? .body : .callout).foregroundStyle(number == 0 ? .primary : .secondary).fixedSize(horizontal: false, vertical: true)
            }
            if plan.isUpToDate, let addition = plan.addition {
                DisclosureGroup {
                    ScrollView { Text(verbatim: addition.lines).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 64)
                } label: {
                    Text(addition.words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Takes a folder off the list, and asks what becomes of the items that are out of iCloud.
struct Removal: ViewModifier {
    @ObservedObject var plan: Plan
    @Binding var isAsked: Bool

    func body(content: Content) -> some View {
        let path = plan.folder ?? "", items = plan.model.folders.first { $0.path == path }?.items ?? []
        content.alert("Remove “\(plan.name)” from iFence?", isPresented: $isAsked) {
            if items.isEmpty {
                Button("Remove") { plan.model.stopWatching(path) }
            } else {
                Button("Leave on This Mac Only") { plan.model.stopWatching(path) }
                Button("Put Back in iCloud") { Task { await plan.model.putBack(path) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Without a look at it, nobody knows what is out of iCloud.
            Text("New items in it then go to iCloud." + (items.isEmpty ? plan.watched?.isKnown == true ? "" : " What is out of iCloud already stays out, on this Mac only." : " What should become of the \(count(items.count, "item")), \(sizeText(items.size)), that \(items.count == 1 ? "is" : "are") out of iCloud?"))
        }
    }
}
