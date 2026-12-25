import AppKit
import SkyfallSession
import SwiftUI

@MainActor final class PersonalGuide {
    static let shared = PersonalGuide()
    private var panel: NSWindow?
    func show() {
        if panel == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 630, height: 613),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Skyfall"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: CommandGuide())
            w.contentMinSize = NSSize(width: 565, height: 455)
            w.center()
            panel = w
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
    }
    func showDrafts() {
        guard let url = PersonalDrafts.directory, NSWorkspace.shared.open(url) else {
            let alert = NSAlert()
            alert.messageText = "Local Drafts is unavailable"
            alert.informativeText =
                "Skyfall creates this private folder when you ask it to start a new local document in TextEdit. Existing drafts stay on your Mac."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
    }
}

private struct CommandGuide: View {
    @State private var page = 0
    private let examples: [[(String, String, String)]] = [
        [
            (
                "folder", "Find a visible item",
                "In Finder, say “Find the file called Plan dot txt.” Wait for the selection, then say “Now open it.”"
            ),
            (
                "list.number", "Choose by position",
                "“List the files in this folder.” Then “Open the second one.” Skyfall checks that the list still matches."
            ),
            (
                "doc.text.magnifyingglass", "Open and read",
                "“Open Plan dot txt and tell me when we start.” Then “Do the same for Agenda dot txt.” Use local files in the same folder."
            ),
            (
                "arrow.uturn.backward", "Get back to Finder",
                "With the file open in TextEdit, say “Show this file in Finder.”"
            ),
        ],
        [
            (
                "text.magnifyingglass", "Ask about the current document",
                "“What’s the reference number?” Then “Highlight that code.” Say “Select the phrase pickup time” to find specific words."
            ),
            (
                "doc.plaintext", "Check an answer",
                "Say “Where did you get that?” to see related lines quoted from the same document. Check whether they support the answer."
            ),
            (
                "text.quote", "Revise the last reply",
                "“Write a short reminder about the meeting.” Then “Make that shorter.” Or “Translate that message into Spanish.”"
            ),
            (
                "square.and.pencil", "Start a local file",
                "“Open TextEdit and create a new local document and type Project checklist.” The literal words go in a new text file. Say “Open my local drafts” to see the folder."
            ),
            (
                "clock.arrow.circlepath", "Recall a reply",
                "“What was your first answer?” or “Repeat that.” Ask “Recap our conversation” for recent turns in this window."
            ),
        ],
        [
            (
                "equal.square", "Make a calculation",
                "“Open Calculator and add forty seven and twenty eight, then multiply the result by three.” Wait for the display to settle."
            ),
            (
                "arrow.triangle.2.circlepath", "Correct a number",
                "“Subtract eight from that.” Then “Actually, make that five instead.” A changed display ends the reference."
            ),
            (
                "clock", "Work back from a deadline",
                "With a schedule visible, say “When should we start a 45 minute test to finish by the review?” Then “And in 24-hour format?”"
            ),
            (
                "dollarsign.circle", "Check a short expense list",
                "Use one named dollar amount per line. “What’s the total?” Then “How much of the budget remains?”"
            ),
        ],
        [
            (
                "doc.text", "Use an invoice",
                "With the file visible in Finder, try “Open Quote dot PDF and find the grand total.” Then “Split that among four people in Calculator.”"
            ),
            (
                "arrow.left.arrow.right", "Move between apps",
                "“Put the result in a new TextEdit note.” Then “Take me back to the original PDF.” Keep the original open."
            ),
            (
                "tablecells", "Work with a table",
                "“Use Shifts dot CSV to total the hours for approved entries.” Then “Break that down by team.” Say “Show those results in Numbers.”"
            ),
            (
                "square.and.pencil", "Revise a draft",
                "“Add a title called Team briefing.” A revision creates another local copy. Say “Show me the new file in Finder.”"
            ),
            (
                "text.cursor", "Use a selection",
                "Select a passage, then say “Put just the selected text in a new TextEdit file.” Skyfall checks the selection without using your clipboard."
            ),
        ],
        [
            (
                "clock.arrow.circlepath", "Return to an earlier session",
                "“What were we doing in the previous session?” Try “What did we do before that?” or “The one about the museum.”"
            ),
            (
                "list.number", "Use the recap",
                "“Show me the last three answers.” Try “Read the second one.” For prices in one currency try “Add the first two amounts.”"
            ),
            (
                "bookmark", "Save a detail",
                "“Remember that the workshop starts at 4 PM.” Later ask “What time was the workshop again?” Then “When should I leave for a 20 minute walk?”"
            ),
            (
                "rectangle.stack", "Start fresh",
                "“Start a new session” releases current windows and selections. Recent answers remain available for up to two hours, including after a restart."
            ),
            (
                "lock.fill", "What stays local",
                "Up to 120 short exchanges and saved facts are encrypted on this Mac. Web pages and selected passages stay out of saved conversations. Actions still need a current, verified target."
            ),
            (
                "eraser", "Forget an exchange",
                "“Forget my last request” removes the most recent saved exchange. The menu lets you turn two-hour memory off and clear it."
            ),
        ],
        [
            (
                "safari", "Follow a link",
                "On an ordinary page, say “Open the Visitor guide link.” Use the full visible label. A link must stay on the same site. Ask “Go back to the previous page” if there is a verified link back."
            ),
            (
                "line.3.horizontal.decrease.circle", "Choose from listings",
                "Try “Which beginner workshop starts after 2 PM and costs under $40?” Then “Open the details for that one.” This needs one match with an unambiguous details link."
            ),
            (
                "chevron.down.circle", "Combine steps",
                "“Follow Getting here, expand Parking information, then tell me what day parking costs.” Skyfall checks each change and stops if a step can’t be verified."
            ),
            (
                "doc.on.doc", "Make a local note",
                "Ask a question on the page, then say “Put that answer in a new TextEdit note.” To return, say “Go back to the original page.”"
            ),
            (
                "checkmark.square", "Fill a practice form",
                "Try “Put 3 in the Group size field” or “Check Include bike parking.” Use empty fields with clear labels. Sites can see input as you type, even before submission. Keep sensitive details out."
            ),
            (
                "tablecells", "Work with a table",
                "Try “Total the visible costs by category, highest first.” Then “Break those same costs down by trip.” Ask for the breakdown in a new Numbers table."
            ),
            (
                "lock.shield", "Stay in control",
                "Use a normal browser window. Private pages, account actions and submitting forms are outside these shortcuts. A later step may stop after earlier steps have already taken effect."
            ),
        ],
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill").font(.system(size: 39)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Voice commands").font(.title2.bold())
                    Text("Try these examples with your own file names and numbers.").foregroundStyle(.secondary)
                }
            }
            Picker("Commands", selection: $page) {
                Text("Finder").tag(0)
                Text("Documents").tag(1)
                Text("Math").tag(2)
                Text("Across apps").tag(3)
                Text("Memory").tag(4)
                Text("Browser").tag(5)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    ForEach(examples[page].indices, id: \.self) { i in
                        let entry = examples[page][i]
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: entry.0).foregroundStyle(.secondary).frame(width: 22, height: 19)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.1).font(.headline)
                                Text(entry.2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.vertical, 5)
            }
            Divider()
            Text(
                "Say “Clear my conversation” to forget recent replies and selected items. This leaves your action history and files in place."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Label("Stop with ⇧⌘Esc", systemImage: "stop.circle").font(.callout.weight(.medium))
                Spacer()
                Button("Show Local Drafts") { PersonalGuide.shared.showDrafts() }
            }
        }.padding(23).frame(minWidth: 565, minHeight: 455)
    }
}
