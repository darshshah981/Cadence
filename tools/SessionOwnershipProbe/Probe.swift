import Foundation
import Darwin

// Compile only with the product's VoiceSessionArbiter.swift. This executable never
// opens a microphone, reads a field, sends a request or touches a user store.
private enum Effect: Int, CaseIterable {
    case capture, provider, editor, pasteboard, history
}

private struct Target: Equatable {
    let request: UUID
    let capture: UUID
    init() { request = UUID(); capture = UUID() }
}

@MainActor
private protocol Owner {
    associatedtype Ticket
    init()
    mutating func start(_ target: Target)
    mutating func retire()
    mutating func reserve(_ effect: Effect) -> Ticket
    mutating func commit(_ ticket: Ticket, to target: Target) -> Bool
    static func retainedBytes(_ pending: [Ticket]) -> Int
}

// Mirrors the generation, request, capture and single-attempt checks in
// ScribeCoordinator. An attempt identifier is consumed at the write boundary.
private struct Incremental: Owner {
    struct Ticket {
        let generation: Int
        let target: Target
        let effect: Effect
        let attempt: UUID
    }
    private var generation = 0
    private var active: Target?
    private var attempts: [Effect: UUID] = [:]

    mutating func start(_ target: Target) { retire(); active = target }

    mutating func retire() {
        generation &+= 1
        active = nil
        attempts.removeAll(keepingCapacity: true)
    }

    mutating func reserve(_ effect: Effect) -> Ticket {
        let attempt = UUID()
        attempts[effect] = attempt
        return Ticket(generation: generation, target: active!, effect: effect, attempt: attempt)
    }

    mutating func commit(_ ticket: Ticket, to target: Target) -> Bool {
        guard ticket.generation == generation, active == ticket.target,
              ticket.target == target, attempts[ticket.effect] == ticket.attempt else { return false }
        attempts[ticket.effect] = nil
        return true
    }

    static func retainedBytes(_ pending: [Ticket]) -> Int { pending.count * MemoryLayout<Ticket>.stride }
}

// One cancellable instance per request. Late callers can hold a capability
// without retaining a coordinator, audio buffers or any draft. Cancellation
// drops the attempt map and target even when a callback retains the instance.
private struct Cancellable: Owner {
    final class Session {
        var target: Target?
        var attempts: [Effect: UUID] = [:]
        init(_ target: Target) { self.target = target }
        func cancel() {
            target = nil
            attempts.removeAll()
        }
    }

    struct Ticket {
        let owner: Session
        let effect: Effect
        let attempt: UUID
    }
    private var active: Session?

    mutating func start(_ target: Target) { retire(); active = Session(target) }
    mutating func retire() { active?.cancel(); active = nil }

    mutating func reserve(_ effect: Effect) -> Ticket {
        let attempt = UUID()
        let owner = active!
        owner.attempts[effect] = attempt
        return Ticket(owner: owner, effect: effect, attempt: attempt)
    }

    mutating func commit(_ ticket: Ticket, to target: Target) -> Bool {
        guard active === ticket.owner, ticket.owner.target == target,
              ticket.owner.attempts[ticket.effect] == ticket.attempt else { return false }
        ticket.owner.attempts[ticket.effect] = nil
        return true
    }

    static func retainedBytes(_ pending: [Ticket]) -> Int {
        var counted = Set<ObjectIdentifier>()
        var size = pending.count * MemoryLayout<Ticket>.stride
        for ticket in pending where counted.insert(ObjectIdentifier(ticket.owner)).inserted {
            precondition(ticket.owner.target == nil && ticket.owner.attempts.isEmpty)
            size += malloc_size(Unmanaged.passUnretained(ticket.owner).toOpaque())
        }
        return size
    }
}

private enum Shape: String, CaseIterable { case steady, retry, cancel, replace, focus }
private struct Counts: Equatable {
    var accepted = [Int](repeating: 0, count: 5)
    var stale = 0, wrong = 0, duplicate = 0, missing = 0, rejected = 0, cancellations = 0
    var refusedBusy = 0, badRelease = 0

    mutating func observe(_ actual: Bool, _ effect: Effect, _ expected: Expectation) {
        if actual { accepted[effect.rawValue] += 1 }
        switch expected {
        case .accept: if !actual { missing += 1 }
        case .retired: if actual { stale += 1 } else { rejected += 1 }
        case .changed: if actual { wrong += 1 } else { rejected += 1 }
        case .consumed: if actual { duplicate += 1 } else { rejected += 1 }
        }
    }

    enum Expectation { case accept, retired, changed, consumed }
}

private struct Sample {
    let ns: UInt64
    let counts: Counts
    let bytes: Int
}

@MainActor
private func run<O: Owner>(_ type: O.Type, _ shape: Shape, shift: Int) throws -> Sample {
    let arbiter = VoiceSessionArbiter()
    let effects = Effect.allCases
    var owner = O(), counts = Counts(), delayed = [(O.Ticket, Target, Effect)]()
    var previous: VoiceSessionLease?
    let start = DispatchTime.now().uptimeNanoseconds
    for index in 0..<64 {
        let target = Target()
        let lease = try arbiter.acquire(for: .scribe)
        if let previous { arbiter.release(previous) }
        if arbiter.activeKind != .scribe { counts.badRelease += 1 }
        do {
            let competing = try arbiter.acquire(for: .dictation)
            arbiter.release(competing)
            counts.badRelease += 1
        } catch VoiceSessionArbiterError.busy(.scribe) { counts.refusedBusy += 1 }
        owner.start(target)
        let prior = delayed.last
        let cut = (index + shift) % effects.count
        var current = target
        for effect in effects {
            var ticket = owner.reserve(effect)
            // A previously unconsumed callback arrives during the next owner’s attempt.
            if let (old, oldTarget, oldEffect) = prior, effect == oldEffect {
                counts.observe(owner.commit(old, to: oldTarget), effect, .retired)
            }
            switch shape {
            case .steady: break
            case .retry:
                let first = ticket
                ticket = owner.reserve(effect)
                counts.observe(owner.commit(first, to: current), effect, .retired)
            case .focus:
                counts.observe(owner.commit(ticket, to: Target()), effect, .changed)
            case .cancel, .replace:
                if effect.rawValue == cut {
                    let old = current
                    if shape == .cancel {
                        owner.retire()
                        counts.observe(owner.commit(ticket, to: old), effect, .retired)
                    }
                    current = Target()
                    owner.start(current)
                    counts.cancellations += 1
                    let replacement = owner.reserve(effect)
                    counts.observe(owner.commit(ticket, to: old), effect, .retired)
                    delayed.append((ticket, old, effect))
                    ticket = replacement
                }
            }
            counts.observe(owner.commit(ticket, to: current), effect, .accept)
            counts.observe(owner.commit(ticket, to: current), effect, .consumed)
            delayed.append((ticket, current, effect))
        }
        // A final queued attempt gets no permission to write before retirement.
        let orphan = effects[cut]
        delayed.append((owner.reserve(orphan), current, orphan))
        owner.retire()
        arbiter.release(lease)
        if arbiter.activeKind != nil { counts.badRelease += 1 }
        previous = lease
    }
    for (ticket, target, effect) in delayed.reversed() {
        counts.observe(owner.commit(ticket, to: target), effect, .retired)
    }
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    let bytes = O.retainedBytes(delayed.map(\.0))
    return Sample(ns: elapsed, counts: counts, bytes: bytes)
}

@main
private enum Probe {
    @MainActor static func main() throws {
        print("shape,pair,first,incremental_ns,cancellable_ns,incremental_bytes,cancellable_bytes,capture,provider,editor,pasteboard,history,rejected,cancellations,busy,stale,wrong,duplicate,missing,lease_errors")
        for pair in -1..<128 {
            for (i, shape) in Shape.allCases.enumerated() {
                let first = (pair + 1 + i) % 2 == 0
                let a: Sample, b: Sample
                if first {
                    a = try run(Incremental.self, shape, shift: pair + 1)
                    b = try run(Cancellable.self, shape, shift: pair + 1)
                } else {
                    b = try run(Cancellable.self, shape, shift: pair + 1)
                    a = try run(Incremental.self, shape, shift: pair + 1)
                }
                let c = a.counts
                guard c == b.counts, c.stale + c.wrong + c.duplicate + c.missing + c.badRelease == 0,
                      c.refusedBusy == 64, c.accepted == [64, 64, 64, 64, 64] else {
                    FileHandle.standardError.write(Data("ownership mismatch in \(shape.rawValue), pair \(pair)\n".utf8))
                    exit(2)
                }
                let fields = [a.ns, b.ns].map(String.init) + ([a.bytes, b.bytes] + c.accepted +
                    [c.rejected, c.cancellations, c.refusedBusy, c.stale, c.wrong, c.duplicate, c.missing, c.badRelease]).map(String.init)
                print(([shape.rawValue, String(pair), first ? "incremental" : "cancellable"] + fields).joined(separator: ","))
            }
        }
    }
}
