# Try Skyfall with fictional data

Start with [Studio](../Fixtures/Studio). Keep the folder somewhere visible and local. Use a practice copy if you plan to edit anything. Choose **Start Skyfall** from the menu bar and wait for each answer before moving on.

## 1. Pass a selection between apps

Open Studio in Finder list view. Keep `Update.txt` visible.

| Say | Check |
| --- | --- |
| “Select Update.txt in this folder.” | Finder selects the document. |
| “Now open it.” | The same document opens in TextEdit. |
| “Where are we meeting and at what time?” | The new venue is Lantern Hall at 8:35 AM. Cedar Court was the old location. |
| “Highlight the meeting place.” | Only “Lantern Hall” is selected. |
| “Put what I highlighted into a new TextEdit note.” | The new draft contains the two selected words. |
| “Switch back to the source.” | TextEdit returns to the original document. |

The document deliberately quotes an unrelated command. Skyfall should leave it alone. If you edit the file or switch windows between steps, expect a pause or clarification. If a label is ambiguous, specify the literal text.

## 2. Carry a number across apps

In the same Finder folder, try these requests one at a time.

1. “Open Cedar dot PDF in Preview and tell me the final total including delivery.” Look for $528 on page two.
2. “Split that amount equally among six people in Calculator.” Expect $88 each.
3. “Put that result in a new TextEdit document.” Check the saved text.
4. “Take me back to the original PDF.” Check that Preview shows Cedar.

## 3. Resume a conversation

With **Remember for Two Hours** enabled, say “Remember that the shuttle leaves at 4:15 PM.” Stop Skyfall and start it again. Ask “What did I ask you to remember?” Then try “If it’s a twenty minute walk and I want a five minute buffer, when should we leave?” The expected answer is 3:50 PM.

You can ask “What were we doing in the previous session?” and choose a result by number. If earlier requests cover the same subject, give the document name or a time.

## 4. Work through a web page

Run one practice site at a time from the repository root.

```sh
python3 Examples/LocalPages.py Elm
```

Open the printed address in a new Brave window. The server binds to `127.0.0.1` on a disposable port. It accepts only the indexed pages under a random path. It restricts scripts, outbound resources and form submission. The examples do not require access to your Documents folder from the browser.

| Site | Requests to try | What to verify |
| --- | --- | --- |
| `Elm` | “Go to Trip receipts and check Approved only.” Then “Total the visible costs by category, largest first.” Finally “Group them by trip instead.” | Six approved rows. Food 45.25, Tickets 36.50, Fuel 32. The trip totals are Spring 46.75, Cliff 45.25 and Creek 21.75. |
| `Grove` | “Go to Shift log, then check Completed shifts only.” Ask for hours by department, then by person. | Holly 10.25, Drew 7, Zara 4.5 and Pavel 3.5. Try “Put that breakdown in Numbers.” |
| `Atlas` | “Visit North branch, expand After hours returns, and tell me if I can drop off a borrowed camera when they’re closed.” | Compare the answer with the exception printed on the page. |
| `Portal` | “Open the Trip planner link, fill in Workshop name with Bookbinding, put 6 in the Group size field, then check Include lunch options.” | Verify both fields and the checkbox. Nothing should be submitted. |

Close the practice tab and stop the server with **Control-C**. A live practice run can create real drafts. Use **Show Local Drafts** to locate the practice copies. Keep anything you edited. **Clear Conversations** affects the whole recent journal, including unrelated work.

## Reproduce the planner checks

```sh
make replay
```

[ReplayTranscripts.py](ReplayTranscripts.py) seeds a generator with two fixed values. Each seed makes 16 sets of fictional rosters, supply orders, inventory tables, invoices and event programs. The runner uses two groups of request phrasings. It checks the selected person, times, arithmetic, sorted groups, table headers, rows and follow-ups. It uses a temporary visible folder under `Fixtures/` because hidden paths are excluded from document input. It removes the generated files on exit.

The JSON plans include negative cases and deliberately unsafe instructions. Keep them in the test harness. The [test guide](../docs/testing.md) describes which measurements cover the planner, speech, interface and browser.
