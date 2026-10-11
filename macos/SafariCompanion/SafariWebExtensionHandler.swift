import SafariServices
import Foundation
import TabnaxCore

private final class SafariTransport: @unchecked Sendable {
    static let shared = SafariTransport()
    private let lock = NSLock()
    private var peer: BrowserPeer?
    private var commands: [[String:Any]] = []
    private func connectedPeer() -> BrowserPeer? {
        lock.lock(); defer { lock.unlock() }
        if let peer { return peer }
        guard let socket = BrowserWire.connectSocket() else { return nil }
        let next = BrowserPeer(socket); peer = next
        Thread.detachNewThread { [self,next] in
            while let data = next.read() {
                guard let command = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { break }
                lock.lock(); if commands.count < 32 { commands.append(command) }; lock.unlock()
            }
            lock.lock(); next.close(); if peer === next { peer = nil; commands.removeAll() }; lock.unlock()
        }
        return next
    }
    private func replies(for connection: String) -> [String:Any] {
        lock.lock(); defer { lock.unlock() }
        let outgoing = commands.filter { $0["connection"] as? String == connection }
        commands.removeAll { $0["connection"] as? String == connection }
        return ["commands":outgoing]
    }
    func exchange(_ message: BrowserMessage) async -> [String:Any] {
        guard let peer = connectedPeer() else { return ["error":"Open Tabnax to connect"] }
        guard let data = try? JSONEncoder().encode(message) else { return ["error":"Invalid message"] }
        // A request acknowledges a completed bounded write. Awaiting chunks at the
        // companion now provides backpressure instead of filling the native queue.
        guard await peer.sendAndWait(data) else { return ["error":"Browser connection write failed"] }
        return replies(for: message.connection)
    }

}
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context:NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let result: [String:Any]
        if let object = request?.userInfo?[SFExtensionMessageKey],
           let data = try? JSONSerialization.data(withJSONObject:object),
           var message = try? JSONDecoder().decode(BrowserMessage.self,from:data) {
            message.browser = .safari
            if let checked = try? message.validated() {
                let reply = SafariReply(context)
                Task { reply.complete(await SafariTransport.shared.exchange(checked)) }
                return
            }
            else { result = ["error":"Private or invalid browser data rejected"] }
        } else { result = ["error":"Invalid companion message"] }
        let response = NSExtensionItem(); response.userInfo = [SFExtensionMessageKey:result]
        context.completeRequest(returningItems:[response])
    }
}

private final class SafariReply: @unchecked Sendable {
    let context: NSExtensionContext
    init(_ context: NSExtensionContext) { self.context = context }
    func complete(_ result: [String:Any]) {
        let response = NSExtensionItem(); response.userInfo = [SFExtensionMessageKey:result]
        context.completeRequest(returningItems:[response])
    }
}
