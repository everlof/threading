#if DEBUG
import Foundation
import ThreadingRemoteKit

/// Canned Linked Workroom data for the `workroom-inbox` and `workroom-question` demo scenes, so
/// the participant's screens can be photographed and checked without a Mac. The model answers
/// from here instead of the network only while one of those scenes is running.
enum MobileWorkroomFixture {
    static var isActive: Bool {
        switch MobileDemoScene.current {
        case .workroomInbox, .workroomQuestion: return true
        default: return false
        }
    }

    static let questionID = "5d0d2c3e-8f1a-4d6e-9a51-2b7c0e4f9a10"
    /// The answered question with a follow-up waiting, as `workroom-conversation` opens it.
    static let answeredID = "a1f3c9d2-6b4e-4f0a-8c2d-7e5b1a9c3f20"
    private static var replyID: String { answeredID }
    private static let openID = "c7e2a4b1-3d5f-4a6c-9e8b-1f0d2c3a4b30"
    private static let doneID = "e9b1d3f5-7a2c-4e6b-8d0f-3c5a7e9b1d40"
    private static let now = Date().timeIntervalSince1970

    static var inbox: RemoteWorkroomInboxDTO {
        RemoteWorkroomInboxDTO(
            viewer: .participant,
            personName: "Viktor",
            language: "sv",
            sections: [
                RemoteWorkroomSectionDTO(kind: .replies, items: [
                    summary(replyID, "Gäller gränsen även asfalt med tjära?", state: .answered,
                            preview: "Tack för svaret! En följdfråga: ska gränsen 0,5 mg/kg gälla även när asfalten innehåller tjära?",
                            age: 300),
                ], next: 0, more: false),
                RemoteWorkroomSectionDTO(kind: .open, items: [
                    summary(questionID, "Ska asfalt med bara PAH-summa granskas?", state: .open, preview: nil, age: 1_800),
                    summary(openID, "Stämmer sammanfattningen av SONDA-753?", state: .open, preview: nil, age: 3_600),
                ], next: 0, more: true),
                RemoteWorkroomSectionDTO(kind: .recent, items: [
                    summary(doneID, "Vilket labb används för slamprover?", state: .answered, preview: nil, age: 86_400),
                ], next: 0, more: false),
            ],
            state: RemoteWorkroomStateDTO(version: "fixture", waiting: 3)
        )
    }

    /// One chat's questions as its owner reads them from the chat's Workspace: what waits first,
    /// by the person it waits on, then the rest — or, as an older Mac answers, everything it
    /// asked, newest first, whoever it went to.
    static func chatInbox(waiting: Bool) -> RemoteWorkroomInboxDTO {
        let viktors = summary(questionID, "Ska asfalt med bara PAH-summa granskas?", state: .open, preview: nil, age: 1_800,
                              colour: viktorColour)
        let annas = summary(openID, "Stämmer sammanfattningen av SONDA-753?", state: .open, preview: nil, age: 3_600,
                            person: "Anna", colour: annaColour)
        let answered = [
            summary(replyID, "Gäller gränsen även asfalt med tjära?", state: .answered, preview: nil, age: 300,
                    colour: viktorColour),
            summary(doneID, "Vilket labb används för slamprover?", state: .answered, preview: nil, age: 86_400,
                    person: "Anna", colour: annaColour),
        ]
        let sections = waiting
            ? [RemoteWorkroomSectionDTO(kind: .open, items: [viktors, annas], next: 0, more: false, groups: [
                RemoteWorkroomWaitingGroupDTO(name: "Viktor", shown: 1, waiting: 1, colour: viktorColour),
                RemoteWorkroomWaitingGroupDTO(name: "Anna", shown: 1, waiting: 1, colour: annaColour),
               ]),
               RemoteWorkroomSectionDTO(kind: .latest, items: answered, next: 0, more: false)]
            : [RemoteWorkroomSectionDTO(kind: .latest, items: [answered[0], viktors, annas, answered[1]], next: 0,
                                        more: false)]
        return RemoteWorkroomInboxDTO(viewer: .owner, personName: nil, language: nil, sections: sections,
                                      state: RemoteWorkroomStateDTO(version: "fixture", waiting: 2))
    }

    static func question(id: String) -> RemoteWorkroomQuestionDTO {
        switch id {
        case answeredID: return answered
        case ownerQuestionID: return asTheOwnerReadsIt
        default: return open(id: id)
        }
    }

    /// The open question as the Mac's owner opens it from their own list: whom it went to heads it.
    static let ownerQuestionID = "b3d5f7a9-1c2e-4b6d-8f0a-2c4e6a8b0d50"
    private static let viktorColour = WorkroomPersonColour.paletteIndex(rank: 0)
    private static let annaColour = WorkroomPersonColour.paletteIndex(rank: 1)

    private static var asTheOwnerReadsIt: RemoteWorkroomQuestionDTO {
        let base = open(id: ownerQuestionID)
        return RemoteWorkroomQuestionDTO(
            id: ownerQuestionID, viewer: .owner, roomTitle: base.roomTitle, askerName: base.askerName,
            personName: base.personName, language: base.language, title: base.title, prompt: base.prompt,
            background: base.background, evidence: base.evidence, fields: base.fields, state: base.state,
            entries: base.entries, latestAnswer: [], latestComment: "", canAnswer: false, canMessage: true,
            canDecline: false, nextQuestionID: nil, version: "fixture", chat: base.chat, roomPurpose: base.roomPurpose,
            personColour: viktorColour
        )
    }

    /// The open question with the conversation that came before its answer.
    private static func open(id: String) -> RemoteWorkroomQuestionDTO {
        RemoteWorkroomQuestionDTO(
            id: id,
            viewer: .participant,
            roomTitle: "Ärendegenomgång november",
            askerName: "Sonda-agenten",
            personName: "Viktor",
            language: "sv",
            title: "Ska asfalt med bara PAH-summa granskas?",
            prompt: "Labbet redovisar bara summan av PAH för några asfaltsprover. Ska de alltid gå till manuell granskning, eller räcker summan för att klassa dem?",
            background: "Sedan oktober skickar ALS bara PAH-summan för asfalt. Klassningen behöver idag de enskilda ämnena.",
            evidence: [
                RemoteWorkroomEvidenceDTO(label: "SONDA-753", text: "Tre prover i oktober saknade enskilda PAH-värden.", source: "Jira SONDA-753"),
            ],
            fields: [
                RemoteWorkroomFieldDTO(
                    id: "rule", kind: .singleChoice, label: "Hur ska de hanteras?", help: nil, required: true,
                    options: [
                        RemoteWorkroomOptionDTO(id: "review", label: "Granska manuellt", consequence: "Ingen klassning förrän någon tittat på provet"),
                        RemoteWorkroomOptionDTO(id: "sum", label: "Klassa på summan", consequence: "Snabbare, men kan ge för sträng klass"),
                    ],
                    unit: nil, minimum: nil, maximum: nil
                ),
                RemoteWorkroomFieldDTO(id: "limit", kind: .number, label: "Gräns för PAH-summa", help: nil, required: false,
                                       options: [], unit: "mg/kg", minimum: 0, maximum: 1_000),
                RemoteWorkroomFieldDTO(id: "summary", kind: .confirm, label: "Stämmer beskrivningen ovan?", help: nil,
                                       required: true, options: [], unit: nil, minimum: nil, maximum: nil),
            ],
            state: .open,
            entries: [
                RemoteWorkroomEntryDTO(id: "e1", kind: .message, author: .person, authorName: "Viktor",
                                       at: now - 2_400, text: "Gäller det även prover från 2023?", shown: [], revision: nil),
                RemoteWorkroomEntryDTO(id: "e2", kind: .message, author: .agent, authorName: "Sonda-agenten",
                                       at: now - 2_200, text: "Ja, alla prover oavsett år. Bara summan redovisas för dem.",
                                       shown: [], revision: nil),
                RemoteWorkroomEntryDTO(id: "e2b", kind: .message, author: .person, authorName: "Viktor",
                                       at: now - 2_100, text: "David, är det här ditt beslut eller mitt?",
                                       shown: [], revision: nil, to: .owner, toName: "David"),
                RemoteWorkroomEntryDTO(id: "e3", kind: .message, author: .owner, authorName: "David",
                                       at: now - 2_000, text: "Viktor, tänk på att det rör sig om ungefär 40 prover i månaden.",
                                       shown: [], revision: nil),
            ],
            latestAnswer: [],
            latestComment: "",
            canAnswer: true,
            canMessage: true,
            canDecline: true,
            nextQuestionID: openID,
            version: "fixture",
            ownerName: "David",
            chat: sondaMark,
            roomPurpose: "Vi går igenom höstens ärenden om asfalt och slam. Dina svar avgör hur proverna klassas.",
            position: 2,
            positionCount: 4
        )
    }

    /// Answered, then asked about by the agent, with the owner's comment between.
    private static var answered: RemoteWorkroomQuestionDTO {
        let base = open(id: answeredID)
        return RemoteWorkroomQuestionDTO(
            id: answeredID, viewer: .participant, roomTitle: base.roomTitle, askerName: base.askerName,
            personName: base.personName, language: base.language, title: "Gäller gränsen även asfalt med tjära?",
            prompt: base.prompt, background: "", evidence: [], fields: base.fields, state: .answered,
            entries: base.entries + [
                RemoteWorkroomEntryDTO(id: "e4", kind: .answer, author: .person, authorName: "Viktor", at: now - 1_500,
                                       text: "Granska alltid när bara summan finns.",
                                       shown: [
                                           RemoteWorkroomShownAnswerDTO(label: "Hur ska de hanteras?", value: "Granska manuellt"),
                                           RemoteWorkroomShownAnswerDTO(label: "Gräns för PAH-summa", value: "0,5 mg/kg"),
                                           RemoteWorkroomShownAnswerDTO(label: "Stämmer beskrivningen ovan?", value: "Stämmer"),
                                       ], revision: 1),
                RemoteWorkroomEntryDTO(id: "e5", kind: .message, author: .agent, authorName: base.askerName,
                                       at: now - 300,
                                       text: "Tack för svaret! En följdfråga: ska gränsen 0,5 mg/kg gälla även när asfalten innehåller tjära?",
                                       shown: [], revision: nil),
            ],
            latestAnswer: [
                RemoteWorkroomFieldAnswerDTO(field: "rule", values: ["review"]),
                RemoteWorkroomFieldAnswerDTO(field: "limit", values: ["0,5"]),
                RemoteWorkroomFieldAnswerDTO(field: "summary", values: [RemoteWorkroomConfirmation.agree.rawValue]),
            ],
            latestComment: "Granska alltid när bara summan finns.",
            canAnswer: true, canMessage: true, canDecline: false, nextQuestionID: questionID, version: "fixture",
            ownerName: base.ownerName, chat: base.chat, roomPurpose: base.roomPurpose, position: 1, positionCount: 4
        )
    }

    /// The chats that asked Viktor: one with a message waiting, one with questions, one done.
    static var chats: RemoteWorkroomChatsDTO {
        RemoteWorkroomChatsDTO(chats: [
            RemoteWorkroomChatDTO(mark: sondaMark, name: "Sonda-agenten",
                                  rooms: [RemoteWorkroomChatRoomDTO(
                                      title: "Ärendegenomgång november",
                                      purpose: "Vi går igenom höstens ärenden om asfalt och slam. Dina svar avgör hur proverna klassas.",
                                      closesAt: now + 14 * 86_400)],
                                  waiting: 3, unread: 1),
            RemoteWorkroomChatDTO(mark: RemoteWorkroomChatMarkDTO(key: "fixturerecycling", colour: 4, shape: 0, texture: 0,
                                                                  symbol: "♻️"),
                                  name: "ÅTERVINNING",
                                  rooms: [RemoteWorkroomChatRoomDTO(
                                      title: "Återvunna massor: gränslista enligt POP-förordningens bilaga I",
                                      purpose: "Vi tar fram en gränslista för återvunna massor. Dina svar avgör vilka ämnen och gränsvärden listan visar.",
                                      closesAt: now + 7 * 86_400)],
                                  waiting: 6, unread: 0),
            RemoteWorkroomChatDTO(mark: RemoteWorkroomChatMarkDTO(key: "fixturepackages", colour: 10, shape: 3, texture: 3),
                                  name: "PAKETVAL",
                                  rooms: [RemoteWorkroomChatRoomDTO(title: "Sonda: frågor och beslut, 11 november 2026",
                                                                    purpose: "", closesAt: nil)],
                                  waiting: 0, unread: 0),
        ], state: RemoteWorkroomStateDTO(version: "fixture", waiting: 9))
    }

    /// One chat's questions: the fixture inbox, as the Sonda agent's.
    static func inbox(chat: String?) -> RemoteWorkroomInboxDTO {
        chat == sondaMark.key ? inbox : RemoteWorkroomInboxDTO(
            viewer: .participant, personName: "Viktor", language: "sv",
            sections: [RemoteWorkroomSectionDTO(kind: .open, items: [], next: 0, more: false)],
            state: inbox.state
        )
    }

    private static let sondaMark = RemoteWorkroomChatMarkDTO(key: "fixturesonda", colour: 1, shape: 2, texture: 2)

    private static func summary(_ id: String, _ title: String, state: RemoteWorkroomQuestionState,
                                preview: String?, age: TimeInterval, person: String = "Viktor",
                                colour: Int? = nil) -> RemoteWorkroomQuestionSummaryDTO {
        RemoteWorkroomQuestionSummaryDTO(
            id: id, title: title, roomTitle: "Ärendegenomgång november", askerName: "Sonda-agenten",
            personName: person, state: state, unreadPreview: preview, askedAt: now - age, updatedAt: now - age,
            chat: sondaMark, personColour: colour
        )
    }
}
#endif
