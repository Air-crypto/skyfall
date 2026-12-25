import Foundation
import SkyfallCore

@testable import SkyfallSession

@main struct IntentCheck {
    static func main() {
        let room = [
            "", "uh, um", "Hey", "Okay, okay.", "Really?", "See you tomorrow", "Hi, how're you?",
            "Hey what's up?", "Can you pass the salt?", "Are you coming to the party?",
            "Do you want to grab some coffee?", "How was the game?", "Could you close the door?",
            "Could you open a bottle for me?", "Do you want to open that file later?",
            "Did you hear what my friend said?", "Let's go grab dinner.", "Are we still on for tonight?",
            "What time are we leaving?", "How much did you pay for that laptop?", "How are you?",
            "Who are you going with?", "What are you doing tonight?", "How's it going?",
            "What's for dinner?", "What's your favorite food?", "What do you think of that movie?",
            "What are we doing for lunch?", "Hey Ari, open the door", "How about we try that café?",
            "Did you open the file I sent?", "We should open Finder and look around later.",
            "I just told him to click the button.", "When I say click save it works.",
            "I said, open Calculator, but nothing happened.", "My friend said open that file.",
            "She asked me to open Notes.", "He could open the project on his Mac.",
            "I was going to select another tab.", "I wonder if he can open it.",
            "It was a draft about our last meeting.", "The download ended earlier.",
            "I know what I said earlier.", "The browser was open.", "Find me after class.",
            "Tell me about your day.", "I think that was my last question.", "Thanks for your help.",
            "Go ahead", "Looks good", "Don't", "stop", "cancel", "No, never mind.",
            "Could you pass it over here?", "Can you bring me my phone?", "What about dinner?",
            "I like this song.", "Can you tell him to open it?", "I will send that to you tonight.",
            "Want to watch something?", "What time do you get off work?", "How many people are coming?",
            "How much do you want for it?", "What is happening tonight?", "What is everyone doing?",
            "What time is dinner?", "What is your favorite app?", "I want to tell you about work.",
            "Can you pick me up at 8?", "What did you have for breakfast?", "Open the fridge please.",
        ]
        let commands = [
            "Open Finder.", "Okay, open the invoice.", "Now open it.", "Can you open the PDF?",
            "Could you switch to Brave and open a new tab?", "Please select that file.",
            "Click the blue button", "Double-click it", "Go back", "Press command L",
            "Scroll down", "Scroll up a little", "Type Hello world", "Select the second one",
            "Summarize the article on screen", "Can you search for oak furniture?",
            "Which item costs the most?", "Calculate 17 times 34.", "What is 81 divided by 9?",
            "What did we work on in the last session?", "Remind me what we talked about earlier",
            "What did you say earlier?", "Where did we leave off?", "Repeat that", "Make it shorter",
            "Show me the last answer.", "What time is it?", "Can you tell me what this file is about?",
            "Read the selected text", "Find my notes in the Downloads folder", "Search the current page",
            "Open Calculator and add 12 and 30", "What is the total on the page?",
            "Which row has the lowest price?", "Who wrote this document?", "How many items are listed?",
            "Write a summary of this report", "Clear the context", "Zoom in", "Open my calendar",
            "What's on my screen?", "Type a reply saying thanks", "Compare the two files",
            "Add 5 and 7 then multiply by three.", "Please use the second tab",
            "What’s the difference between these two items?", "What was my previous question?",
            "How early should we arrive for the workshop?", "Where is the download button?",
            "Go to the next page", "Find the file named Q4", "Could you draft a response?",
            "Switch to TextEdit", "Select all", "Save the document", "Open the folder.",
        ]
        let follow = [
            "Double that.", "And in the morning?", "What about the afternoon?",
            "And from the demo to lunch?", "Make it shorter", "Actually make that three instead.",
            "Tell me again.", "And in 24 hour format?", "The next one.", "Now open it.",
        ]
        var failures = 0
        for x in room where OwnerRequest.directed(x, inContext: true) {
            print("Over-accept:", x)
            failures += 1
        }
        for x in commands where !OwnerRequest.directed(x) {
            print("Miss:", x)
            failures += 1
        }
        for x in follow where !OwnerRequest.directed(x, inContext: true) {
            print("Miss in context:", x)
            failures += 1
        }
        let now = ContinuousClock.now
        precondition(OwnerRequest.accepted(nil, first: .answer(text: "Ready")) == nil)
        precondition(OwnerRequest.accepted(now, first: .decline(reason: "Not actionable")) == nil)
        precondition(OwnerRequest.accepted(now, first: nil) == nil)
        precondition(OwnerRequest.accepted(now, first: .answer(text: "Ready")) == now)
        print(
            "Intent checks", room.count, "background", commands.count, "direct", follow.count,
            "in context, failures", failures)
        if failures != 0 { exit(1) }
    }
}
