import XCTest
@testable import QuickScribeCore

final class AskStateMachineTests: XCTestCase {
    func testQuickAskFullLifecycle() {
        var sm = AskConversationState(activeThinking: .low)
        XCTAssertEqual(sm.state, .hidden)

        sm.beginPolish()
        XCTAssertEqual(sm.state, .pill(.polishing))

        sm.polishSucceeded(kind: .quick, raw: "uh capital australia", polished: "What is the capital of Australia?", serverName: "Mac Studio", modelName: "qwen")
        XCTAssertEqual(sm.state, .pill(.thinking(.low)))
        XCTAssertEqual(sm.turns.count, 1)
        XCTAssertEqual(sm.turns[0].sentPrompt, "What is the capital of Australia?")
        XCTAssertTrue(sm.turns[0].wasEnhanced)

        sm.receiveThinkingDelta()
        XCTAssertEqual(sm.state, .pill(.thinking(.low)))

        sm.receiveFirstAnswerToken()
        XCTAssertEqual(sm.state, .streaming)
        sm.appendAnswerDelta("Canberra.")
        sm.finishStream()
        XCTAssertEqual(sm.state, .done)
        XCTAssertEqual(sm.turns[0].response, "Canberra.")
        XCTAssertFalse(sm.turns[0].isStreaming)
    }

    func testReviewAskGoesThroughConfirmSheet() {
        var sm = AskConversationState()
        sm.beginPolish()
        sm.polishSucceeded(kind: .review, raw: "rename screenshots", polished: "Write a zsh script...", serverName: "Studio", modelName: "qwen")
        guard case .confirming(let draft) = sm.state else { return XCTFail("expected confirming") }
        XCTAssertEqual(draft.originalTranscript, "rename screenshots")
        XCTAssertEqual(draft.enhancedPrompt, "Write a zsh script...")
        XCTAssertNil(draft.enhancementSkippedReason)

        // Cancel when no prior turns returns to hidden.
        XCTAssertTrue(sm.handleEscape(paneHasFocus: true))
        XCTAssertEqual(sm.state, .hidden)
    }

    func testPolishFailureSupportsBothM1AndM2() {
        var m1 = AskConversationState()
        m1.polishFailed(raw: "my words", reason: "timed out", useConfirmSheet: false)
        guard case .error(let err) = m1.state else { return XCTFail("expected M1 error card") }
        XCTAssertTrue(err.canSendAsIs)
        XCTAssertEqual(err.savedPrompt, "my words")

        var m2 = AskConversationState()
        m2.polishFailed(raw: "my words", reason: "timed out", useConfirmSheet: true)
        guard case .confirming(let draft) = m2.state else { return XCTFail("expected M2 confirm sheet") }
        XCTAssertEqual(draft.enhancedPrompt, "my words")
        XCTAssertEqual(draft.enhancementSkippedReason, "timed out")
    }

    func testMinimizeAndUnreadDotWhenFinished() {
        var sm = AskConversationState()
        sm.sendTurn(prompt: "hi", raw: "hi", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")
        sm.receiveFirstAnswerToken()
        sm.minimize()
        XCTAssertEqual(sm.state, .pill(.streamingMinimized))
        sm.receiveFirstAnswerToken()
        XCTAssertEqual(sm.state, .pill(.streamingMinimized), "must stay minimized while streaming")
        sm.finishStream()
        XCTAssertEqual(sm.state, .pill(.doneMinimized(hasUnread: true)))
        sm.expandFromPill()
        XCTAssertEqual(sm.state, .done)
    }

    func testSafeEscapeIgnoresUnfocusedPaneAndClosesFocusedPane() {
        var sm = AskConversationState()
        sm.sendTurn(prompt: "hi", raw: "hi", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")
        sm.receiveFirstAnswerToken()
        XCTAssertFalse(sm.handleEscape(paneHasFocus: false), "unfocused pane must NOT steal Esc")
        XCTAssertEqual(sm.state, .streaming)

        XCTAssertTrue(sm.handleEscape(paneHasFocus: true))
        XCTAssertEqual(sm.state, .done)
        XCTAssertTrue(sm.turns[0].isIncomplete)

        XCTAssertFalse(sm.handleEscape(paneHasFocus: false))
        XCTAssertEqual(sm.state, .done)

        XCTAssertTrue(sm.handleEscape(paneHasFocus: true))
        XCTAssertEqual(sm.state, .hidden)
        XCTAssertTrue(sm.turns.isEmpty, "closing must clear in-memory conversation")
    }

    func testRetryReplacesLastTurnWithoutDuplicating() {
        var sm = AskConversationState()
        sm.sendTurn(prompt: "Explain Swift", raw: "Explain Swift", attachments: [], wasEnhanced: false, serverName: "Mac", modelName: "m1")
        sm.receiveFirstAnswerToken()
        sm.appendAnswerDelta("Partial")
        sm.failStream(.streamInterrupted("drop"), savedPrompt: "Explain Swift")
        XCTAssertEqual(sm.state, .done)
        XCTAssertTrue(sm.turns[0].isIncomplete)
        XCTAssertEqual(sm.turns.count, 1)

        sm.replaceAndRetryLastTurn(serverName: "Studio", modelName: "m2")
        XCTAssertEqual(sm.turns.count, 1, "Retry must replace, never duplicate")
        XCTAssertEqual(sm.turns[0].response, "")
        XCTAssertFalse(sm.turns[0].isIncomplete)
        XCTAssertEqual(sm.turns[0].serverName, "Studio")
        XCTAssertEqual(sm.state, .streaming, "retrying from an open pane should keep it open")
    }

    func testContextOverflowCarryPromptToNewChat() {
        var sm = AskConversationState()
        sm.sendTurn(prompt: "Final question", raw: "Final question", attachments: [], wasEnhanced: false, serverName: "Studio", modelName: "m")
        sm.failStream(.contextLengthExceeded("too long"), savedPrompt: "Final question")
        guard case .error(let err) = sm.state else { return XCTFail("expected error") }
        XCTAssertTrue(err.canStartNewChat)
        let carried = sm.startNewChatCarryingLastPrompt()
        XCTAssertEqual(carried, "Final question")
        XCTAssertTrue(sm.turns.isEmpty)
        XCTAssertEqual(sm.state, .hidden)
    }

    func testTypedFollowUpKeepsPaneOpenAndPreservesSessionContextUntilClosed() {
        var sm = AskConversationState(activeThinking: .low)
        sm.sendTurn(prompt: "First question", raw: "First question", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")
        sm.receiveFirstAnswerToken()
        sm.appendAnswerDelta("First answer.")
        sm.finishStream()
        XCTAssertEqual(sm.state, .done)

        // Follow-up sent while pane is open must remain .streaming (never collapse to .pill).
        sm.sendTurn(prompt: "Tell me more", raw: "Tell me more", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")
        XCTAssertEqual(sm.state, .streaming)
        XCTAssertEqual(sm.turns.count, 2)

        let messages = sm.buildConversationMessages()
        XCTAssertEqual(messages.count, 3)
        XCTAssertEqual(messages[0].role, .user)
        XCTAssertEqual(messages[0].text, "First question")
        XCTAssertEqual(messages[1].role, .assistant)
        XCTAssertEqual(messages[1].text, "First answer.")
        XCTAssertEqual(messages[2].role, .user)
        XCTAssertEqual(messages[2].text, "Tell me more")

        sm.appendAnswerDelta("Here is more context.")
        sm.finishStream()
        XCTAssertEqual(sm.state, .done)

        // Closing the pane ends the session and clears context.
        sm.close()
        XCTAssertEqual(sm.state, .hidden)
        XCTAssertTrue(sm.turns.isEmpty)
        XCTAssertTrue(sm.buildConversationMessages().isEmpty)
    }

    func testSpokenFollowUpWhilePaneOpenKeepsPaneOpenDuringPolishAndStream() {
        var sm = AskConversationState(activeThinking: .medium)
        sm.sendTurn(prompt: "Initial", raw: "Initial", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")
        sm.receiveFirstAnswerToken()
        sm.appendAnswerDelta("Reply.")
        sm.finishStream()
        XCTAssertEqual(sm.state, .done)

        sm.beginPolish()
        XCTAssertEqual(sm.state, .streaming)
        XCTAssertTrue(sm.isPolishingInPane)

        sm.polishSucceeded(kind: .quick, raw: "and also?", polished: "And also expand on that?", serverName: "Local", modelName: "m")
        XCTAssertFalse(sm.isPolishingInPane)
        XCTAssertEqual(sm.state, .streaming)
        XCTAssertEqual(sm.turns.count, 2)
        XCTAssertEqual(sm.buildConversationMessages().count, 3)
    }

    func testThinkingTraceCapturedAndResetOnRetry() {
        var sm = AskConversationState(activeThinking: .low)
        sm.sendTurn(prompt: "Weather?", raw: "Weather?", attachments: [], wasEnhanced: false, serverName: "Local", modelName: "m")

        sm.appendThinkingDelta("Checking local weather. ")
        sm.appendThinkingDelta("57F and breezy.")
        XCTAssertEqual(sm.turns[0].thinkingText, "Checking local weather. 57F and breezy.")
        XCTAssertTrue(sm.turns[0].isThinking)

        sm.receiveFirstAnswerToken(thinkingDuration: 2.1)
        XCTAssertFalse(sm.turns[0].isThinking)
        XCTAssertEqual(sm.turns[0].thinkingDurationSeconds ?? 0, 2.1, accuracy: 0.001)
        XCTAssertEqual(sm.turns[0].thinkingText, "Checking local weather. 57F and breezy.")

        sm.appendAnswerDelta("Grab a light jacket.")
        sm.finishStream()
        XCTAssertFalse(sm.turns[0].isThinking)

        sm.replaceAndRetryLastTurn(serverName: "Local", modelName: "m")
        XCTAssertEqual(sm.turns[0].thinkingText, "")
        XCTAssertFalse(sm.turns[0].isThinking)
        XCTAssertNil(sm.turns[0].thinkingDurationSeconds)
    }
}
