import Foundation

public struct BrowserTabRecord: Codable, Equatable, Sendable {
    public var id: String
    public var window: String
    public var title: String
    public var active: Bool
    public var focusedWindow: Bool
    public var incognito: Bool
    public var group: String?
    public var pinned: Bool?
    public init(id:String,window:String,title:String,active:Bool=false,focusedWindow:Bool=false,incognito:Bool=false,group:String?=nil,pinned:Bool?=nil) {
        self.id=id;self.window=window;self.title=title;self.active=active;self.focusedWindow=focusedWindow;self.incognito=incognito;self.group=group;self.pinned=pinned
    }
}
public struct BrowserMessage: Codable, Sendable {
    public var version: Int
    public var kind: String
    public var connection: String
    public var tabs: [BrowserTabRecord]?
    public var request: String?
    public var selected: Bool?
    public var error: String?
    public var browser: BrowserID?
    public var snapshotID: String?
    public var part: Int?
    public var parts: Int?
    public init(version:Int=1,kind:String,connection:String,tabs:[BrowserTabRecord]?=nil,request:String?=nil,selected:Bool?=nil,error:String?=nil,browser:BrowserID?=nil,snapshotID:String?=nil,part:Int?=nil,parts:Int?=nil) {
        self.version=version;self.kind=kind;self.connection=connection;self.tabs=tabs;self.request=request;self.selected=selected;self.error=error;self.browser=browser;self.snapshotID=snapshotID;self.part=part;self.parts=parts
    }
    public func validated() throws -> Self {
        guard version == 1, ["snapshot","result","hello"].contains(kind), UUID(uuidString:connection) != nil,
              (tabs?.count ?? 0) <= 4000 else { throw SettingsError.invalid("Invalid browser connection message.") }
        if let tabs {
            guard tabs.allSatisfy({ !$0.incognito && !$0.id.isEmpty && $0.id.count <= 256 && !$0.window.isEmpty && $0.window.count <= 256 && $0.title.count <= 4096 }), Set(tabs.map(\.id)).count == tabs.count else { throw SettingsError.invalid("Browser data was rejected: private, duplicate or invalid tab identity.") }
        }
        if snapshotID != nil || part != nil || parts != nil {
            guard kind == "snapshot", tabs != nil, error == nil,
                  let snapshotID, UUID(uuidString:snapshotID) != nil,
                  let part, let parts, (1...64).contains(parts), (0..<parts).contains(part) else {
                throw SettingsError.invalid("Invalid browser snapshot chunk.")
            }
        }
        guard (error?.count ?? 0) <= 300 else { throw SettingsError.invalid("Invalid browser error.") }
        return self
    }
}

/// Partial snapshots never become selectable. Storage is bounded per connection;
/// disconnecting discards the assembler along with that connection's identities.
public struct BrowserSnapshotAssembler: Sendable {
    private var identity: String?
    private var expected = 0
    private var chunks: [Int:[BrowserTabRecord]] = [:]
    private var count = 0
    private var bytes = 0
    private var completed: String?
    public init() {}
    public mutating func accept(_ message: BrowserMessage) throws -> [BrowserTabRecord]? {
        let message = try message.validated()
        guard message.kind == "snapshot", let tabs = message.tabs else { return nil }
        guard let id = message.snapshotID, let part = message.part, let parts = message.parts else {
            self = Self(); return tabs
        }
        if completed == id { return nil }
        if identity != id {
            identity = id; expected = parts; chunks = [:]; count = 0; bytes = 0
        }
        guard expected == parts else { throw SettingsError.invalid("Inconsistent browser snapshot chunks.") }
        if let old = chunks[part] {
            guard old == tabs else { throw SettingsError.invalid("Conflicting browser snapshot chunk.") }
            return nil
        }
        count += tabs.count
        bytes += tabs.reduce(0) { $0 + $1.title.utf8.count + $1.id.utf8.count + $1.window.utf8.count + 512 }
        guard count <= 4000, bytes <= 64 * 1_048_576 else { throw SettingsError.invalid("Browser snapshot exceeds its limit.") }
        chunks[part] = tabs
        guard chunks.count == expected else { return nil }
        let result = (0..<expected).flatMap { chunks[$0]! }
        guard Set(result.map(\.id)).count == result.count else { throw SettingsError.invalid("Duplicate browser tab across chunks.") }
        self = Self(); completed = id
        return result
    }
}
