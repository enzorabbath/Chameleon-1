import AppKit

final class Photo {
    let index: Int
    var raw: Data?
    var image: CGImage?          // as shown (after rotation)
    var original: CGImage?       // as decoded
    var turns = 0                // quarter turns clockwise
    var thumb: CGImage?
    var name: String
    var state = State.waiting

    enum State {
        case waiting, loading, ready
        case incomplete                  // only part of it arrived
        case failed                      // nothing usable arrived
    }
    /// Worth another try: shown with a mark that can be clicked.
    var needsRetry: Bool { state == .incomplete || state == .failed }

    init(index: Int, name: String? = nil) {
        self.index = index
        self.name = name ?? String(format: "%03d", index + 1)
    }
}

/// The pictures currently shown (from the camera or from .raw files) and the selection.
final class PhotoStore {
    static let shared = PhotoStore()

    private(set) var photos: [Photo] = []
    var selected = Set<Int>() { didSet { notify() } }
    var anchor: Int?
    var statusRight = ""
    var progress: Double = 0 { didSet { notify() } }
    var loading = false
    var fromFiles = false

    /// Observers are told to redraw.
    private var observers: [UUID: () -> Void] = [:]
    @discardableResult
    func observe(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = f
        return id
    }
    func removeObserver(_ id: UUID) { observers[id] = nil }
    func notify() { for f in observers.values { f() } }

    var count: Int { photos.count }
    func name(at i: Int) -> String { i < photos.count ? photos[i].name : "\(i + 1)" }

    func reset(count: Int, fromFiles: Bool = false) {
        photos = (0..<count).map { Photo(index: $0) }
        selected = []
        anchor = nil
        self.fromFiles = fromFiles
        notify()
    }

    func setState(_ i: Int, _ s: Photo.State) {
        guard i < photos.count else { return }
        photos[i].state = s
        notify()
    }

    /// The camera went away: what had not arrived yet is not coming.
    func stopWaiting() {
        for p in photos where p.state == .waiting || p.state == .loading { p.state = .failed }
        notify()
    }

    func append(_ p: Photo) {
        photos.append(p)
        notify()
    }

    func set(_ index: Int, raw: Data, image: CGImage) {
        guard index < photos.count else { return }
        let p = photos[index]
        p.raw = raw
        p.original = image
        p.image = Imaging.rotated(image, turns: p.turns)
        p.thumb = p.image.flatMap { Imaging.thumbnail($0, width: 320, height: 240) }
        notify()
    }

    /// Rotate pictures by quarter turns (+1 = clockwise / right, -1 = left).
    func rotate(_ indices: [Int], by d: Int) {
        for i in indices where i >= 0 && i < photos.count {
            let p = photos[i]
            guard let o = p.original else { continue }
            p.turns = ((p.turns + d) % 4 + 4) % 4
            p.image = Imaging.rotated(o, turns: p.turns)
            p.thumb = p.image.flatMap { Imaging.thumbnail($0, width: 320, height: 240) }
        }
        notify()
    }

    var selectedPhotos: [Photo] {
        selected.sorted().compactMap { $0 < photos.count ? photos[$0] : nil }.filter { $0.image != nil }
    }

    // Selection helpers --------------------------------------------------

    /// Classic behaviour: a click toggles, shift-click selects a range.
    func classicClick(_ i: Int, shift: Bool) {
        if shift, let a = anchor {
            for k in min(a, i)...max(a, i) { selected.insert(k) }
        } else if selected.contains(i) {
            selected.remove(i)
        } else {
            selected.insert(i)
            anchor = i
        }
    }

    /// Mac behaviour: click selects one, command toggles, shift extends.
    func macClick(_ i: Int, command: Bool, shift: Bool) {
        if shift, let a = anchor {
            var s = command ? selected : Set<Int>()
            for k in min(a, i)...max(a, i) { s.insert(k) }
            selected = s
        } else if command {
            if selected.contains(i) { selected.remove(i) } else { selected.insert(i) }
            anchor = i
        } else {
            selected = [i]
            anchor = i
        }
    }

    func selectAll() { selected = Set(0..<photos.count) }
    func unselectAll() { selected = [] }
}
