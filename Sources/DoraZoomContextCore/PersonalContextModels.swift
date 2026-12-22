import Foundation

public struct DeicticCalloutFocus: Codable, Equatable, Sendable {
    public var step: Int
    public var targetText: String

    public init(step: Int, targetText: String) {
        self.step = step
        self.targetText = targetText
    }

    public enum CodingKeys: String, CodingKey {
        case step
        case targetText = "target_text"
    }
}

public struct DeicticFocusResult: Codable, Equatable, Sendable {
    public static let maxSurroundingChars = 360

    public var emphasizedText: [String]
    public var typedNotes: [String]
    public var callouts: [DeicticCalloutFocus]
    public var gestureKinds: [String]
    public var surroundingText: String

    public init(
        emphasizedText: [String],
        typedNotes: [String],
        callouts: [DeicticCalloutFocus],
        gestureKinds: [String],
        surroundingText: String
    ) {
        self.emphasizedText = emphasizedText
        self.typedNotes = typedNotes
        self.callouts = callouts
        self.gestureKinds = gestureKinds
        self.surroundingText = surroundingText
    }

    public enum CodingKeys: String, CodingKey {
        case emphasizedText = "emphasized_text"
        case typedNotes = "typed_notes"
        case callouts
        case gestureKinds = "gesture_kinds"
        case surroundingText = "surrounding_text"
    }

    public static let empty = DeicticFocusResult(
        emphasizedText: [],
        typedNotes: [],
        callouts: [],
        gestureKinds: [],
        surroundingText: ""
    )
}

public struct PersonalContextScene: Codable, Equatable, Sendable {
    public var appID: String
    public var appName: String
    public var windowTitle: String? = nil

    public init(appID: String, appName: String, windowTitle: String? = nil) {
        self.appID = appID
        self.appName = appName
        self.windowTitle = windowTitle
    }

    public enum CodingKeys: String, CodingKey {
        case appID = "app_id"
        case appName = "app_name"
        case windowTitle = "window_title"
    }
}

public struct PersonalContextHabit: Codable, Equatable, Sendable {
    public var tool: String
    public var color: String
    public var overrodePreset: Bool

    public init(tool: String, color: String, overrodePreset: Bool) {
        self.tool = tool
        self.color = color
        self.overrodePreset = overrodePreset
    }

    public enum CodingKeys: String, CodingKey {
        case tool
        case color
        case overrodePreset = "overrode_preset"
    }
}

public struct PersonalContextEvent: Codable, Equatable, Sendable {
    public var schema: String
    public var id: String
    public var tStart: String
    public var tEnd: String
    public var modality: String
    public var producer: String
    public var scene: PersonalContextScene
    public var intent: String
    public var focus: DeicticFocusResult
    public var habit: PersonalContextHabit?
    public var redactedCount: Int
    public var artifactRef: String?

    public init(
        schema: String,
        id: String,
        tStart: String,
        tEnd: String,
        modality: String,
        producer: String,
        scene: PersonalContextScene,
        intent: String,
        focus: DeicticFocusResult,
        habit: PersonalContextHabit? = nil,
        redactedCount: Int = 0,
        artifactRef: String? = nil
    ) {
        self.schema = schema
        self.id = id
        self.tStart = tStart
        self.tEnd = tEnd
        self.modality = modality
        self.producer = producer
        self.scene = scene
        self.intent = intent
        self.focus = focus
        self.habit = habit
        self.redactedCount = redactedCount
        self.artifactRef = artifactRef
    }

    public enum CodingKeys: String, CodingKey {
        case schema
        case id
        case tStart = "t_start"
        case tEnd = "t_end"
        case modality
        case producer
        case scene
        case intent
        case focus
        case habit
        case redactedCount = "redacted_count"
        case artifactRef = "artifact_ref"
    }
}

public struct PersonalContextStats: Equatable, Sendable {
    public var eventCount: Int
    public var redactedCount: Int
    public var agentReadCount: Int

    public init(eventCount: Int, redactedCount: Int, agentReadCount: Int) {
        self.eventCount = eventCount
        self.redactedCount = redactedCount
        self.agentReadCount = agentReadCount
    }

    public static let empty = PersonalContextStats(eventCount: 0, redactedCount: 0, agentReadCount: 0)
}

public struct PersonalContextAuditEntry: Codable, Equatable, Sendable {
    public var ts: String
    public var reader: String
    public var client: String?
    public var tool: String?
    public var sinceHours: Double?
    public var query: String?
    public var appID: String?
    public var modality: String?
    public var returnedCount: Int

    public init(
        ts: String,
        reader: String,
        client: String? = nil,
        tool: String? = nil,
        sinceHours: Double? = nil,
        query: String? = nil,
        appID: String? = nil,
        modality: String? = nil,
        returnedCount: Int = 0
    ) {
        self.ts = ts
        self.reader = reader
        self.client = client
        self.tool = tool
        self.sinceHours = sinceHours
        self.query = query
        self.appID = appID
        self.modality = modality
        self.returnedCount = returnedCount
    }

    public enum CodingKeys: String, CodingKey {
        case ts
        case reader
        case client
        case tool
        case sinceHours = "since_hours"
        case query
        case appID = "app_id"
        case modality
        case returnedCount = "returned_count"
    }
}
