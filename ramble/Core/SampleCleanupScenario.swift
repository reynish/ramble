import Foundation

/// Built-in interactive scenarios for the in-app Sample Cleanup & Ramble Simulator.
nonisolated public struct SampleCleanupScenario: Identifiable, Equatable, Sendable {
    public var id: String { title }
    public let title: String
    public let subtitle: String
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let fieldLabel: String
    public let conversation: String
    public let customVocabulary: [String]
    public let category: AppCategory
    public let text: String

    public init(
        title: String,
        subtitle: String,
        appName: String,
        bundleID: String,
        windowTitle: String,
        fieldLabel: String,
        conversation: String,
        customVocabulary: [String] = [],
        category: AppCategory,
        text: String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.fieldLabel = fieldLabel
        self.conversation = conversation
        self.customVocabulary = customVocabulary
        self.category = category
        self.text = text
    }

    /// Parallel held-out multi-point ramble modeled on GitHub Issue #6, targeted at Microsoft Teams
    /// (`**Bold Markdown**`). "Lumen Pulse" appears only passively in thread context (no vocabulary hint)
    /// to demonstrate context-driven ASR near-miss resolution ("Lumen's Pulse" -> "Lumen Pulse").
    public static let expoDebriefRamble = SampleCleanupScenario(
        title: "Expo Debrief Ramble",
        subtitle: "Long ramble → structured Markdown sections, postscript fold-in & cut-off completion",
        appName: "Microsoft Teams",
        bundleID: "com.microsoft.teams2",
        windowTitle: "TransitTech Expo Debrief",
        fieldLabel: "Reply to thread",
        conversation: """
        Maya Lin: Starting a thread for everyone's TransitTech Expo takeaways to combine into the client debrief.
        Owen Patel: Keynote Stage panel notes are in the shared doc—drop your exhibition hall observations here (including Lumen Pulse if you stopped by).
        """,
        customVocabulary: [],
        category: .chat,
        text: """
        I've been asked to share my thoughts, reactions, and insights from the day to fold into the readout for the client who walked the floor with us. I didn't attend any of the keynote stage sessions, which the rest of the team covered, so I think they'll bring more colorful panel feedback. My main takeaway from the exhibition hall is that there were dozens of suppliers selling fare gates, platform screens, PA speakers, ticket kiosks, and CCTV cameras. But there wasn't really anyone talking about a single platform to tie the whole station together. There was very little content about capturing rich, continuous signals on commuters from station entry, while they're moving through the concourse, queuing at the barriers, and finally boarding or exiting. Plenty of the vendors we spoke to did have APIs and webhooks that could feed into that layer, so I don't know if that unifying layer is just missing from transit hubs right now. A few suppliers mentioned that every station operates with wildly different use cases, and some of them are mixed. King's Cross St. Pancras handles international rail, commuter surges, and destination retail, so its needs look completely different from a suburban commuter-only rail stop versus a mixed metro and bus interchange. And once you get into smaller regional stations, the capital budget simply isn't there, which feels like a real gap in the market—especially for an agentic-powered layer spanning station operations, safety, and live passenger guidance. Can you shape this as a message that I can feed back in so it combines cleanly with everyone else's insights from the day? Oh, I wanted to add that I thought the Lumen's Pulse section was the only booth talking about influencing passenger movement through dynamic lighting. They showed how you can nudge crowd flow toward quieter walkways using light cues, and I thought that was the closest we got to being able to
        """
    )

    /// Verbatim GitHub Issue #6 ("Example 1: Stadia expo") with zero vocabulary or proper-noun hints,
    /// targeted at Notion (`.document` Markdown).
    public static let stadiaExpoIssue6 = SampleCleanupScenario(
        title: "Stadia Expo (Issue #6)",
        subtitle: "Verbatim Issue #6 ramble in Notion with zero proper-noun hints",
        appName: "Notion",
        bundleID: "notion.id",
        windowTitle: "Client Event Debrief Notes",
        fieldLabel: "Page body",
        conversation: "",
        customVocabulary: [],
        category: .document,
        text: """
        I've been asked to provide my thoughts, feelings, and insights from the day to share with a client who was also there. I didn't attend any of the grandstand sessions, which the other team did, which I think will probably provide some more colorful feedback. My takeaway from the day is that there were a lot of suppliers there selling seats, screens, speakers, water filling stations, and TV broadcast equipment. But there wasn't really anyone talking about that kind of single platform that you can use. There was not a lot of content there about being able to create rich signals about your attendees from ingress into the stadium while they're moving around the stadium, while they're queuing, and then finally leaving the stadium. Certainly, a lot of the suppliers we talked to had APIs and interfaces to build that layer. I don't know if that's just missing from stadium experiences at the moment. Some of the suppliers we talked to mentioned that because every single stadium has a very different set of use cases, some of them are mixed. The Tottenham Hotspur Stadium puts on a lot of concerts. Its needs are going to be very different from a football stadium that only has men's football at it versus a stadium which is men's and female mixed use. Certainly, when you get into a lot of the smaller stadiums, the investment level isn't there, and so maybe that really is a gap in the market, and especially to do this kind of agentic powered across all of the different streams, operations, security, but also fan engagement. Can you shape this as a message that I can feedback in that can be combined with everyone else's insights from the day? I wanted to add that I thought the Poet's Creator section was the only one that talked about influencing behavior through lighting. They talked about how you can nudge people towards the behavior you want by using the lighting, and I thought that was the closest we got to being able to
        """
    )

    public static let presets: [SampleCleanupScenario] = [
        expoDebriefRamble,
        stadiaExpoIssue6,
        SampleCleanupScenario(
            title: "Slack Thread",
            subtitle: "Short disfluent reply in an active engineering release thread",
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            windowTitle: "#eng-release — Thread",
            fieldLabel: "Reply in thread (#eng-release)",
            conversation: """
            Alice Chen: Are we still shipping v2.4 today or waiting on auth tests?
            Marcus Rivera: Auth migration PR #418 merged, just running integration checks now.
            """,
            category: .chat,
            text: "um hey Alice and Marcus so basically I think we should uh push the release to Thursday morning because PR 418 still needs like two more staging tests"
        ),
        SampleCleanupScenario(
            title: "Code Review",
            subtitle: "Symbol-aware Xcode review comment preserving camelCase identifiers",
            appName: "Xcode",
            bundleID: "com.apple.dt.Xcode",
            windowTitle: "DictationCoordinator.swift — ramble",
            fieldLabel: "Review comment",
            conversation: """
            File: ramble/App/DictationCoordinator.swift
            func triggerStopAndProcess() { ... }
            """,
            category: .codeEditor,
            text: "uh yeah let's rename fetch user data to fetchUserProfile in dictation coordinator and make sure we handle empty transcript error without crashing"
        ),
        SampleCleanupScenario(
            title: "Email Reply",
            subtitle: "Polished client/colleague email reply with thread awareness",
            appName: "Mail",
            bundleID: "com.apple.mail",
            windowTitle: "Re: Q3 Metrics Deck Review",
            fieldLabel: "Message Body",
            conversation: """
            From: Sarah Jenkins <sarah@acme.io>
            Subject: Q3 Metrics Deck Review
            Let me know once you've reviewed slides 4–9 so we can lock Tuesday's sync.
            """,
            category: .email,
            text: "hi Sarah thanks for sending over the Q3 metrics um I reviewed the deck and I think we are ready to schedule the sync for Tuesday at 2 PM let me know if that works best"
        ),
    ]
}
