import AppKit

/// Greeting cards, invitations and calendars from a photo (the box's "Mr. Photo" projects).
/// Each is rendered to a print-ready PDF and opened in Preview.
enum Creations {
    enum Kind { case card, invitation, calendar }

    static func make(_ kind: Kind, photo: CGImage, name: String, parent: NSWindow?) {
        switch kind {
        case .card:
            guard let msg = ask(L.t("card"), fields: [(L.t("cardPrompt"), "Happy Birthday!")], parent: parent)?.first
            else { return }
            render(size: NSSize(width: 504, height: 360), base: "Card") { ctx, r in card(ctx, r, photo, msg) }
        case .invitation:
            guard let v = ask(L.t("invitation"), fields: [(L.t("inviteWhat"), "Birthday Party"),
                                                          (L.t("inviteWhen"), "Saturday at 2 PM"),
                                                          (L.t("inviteWhere"), "Our house")], parent: parent)
            else { return }
            render(size: NSSize(width: 360, height: 504), base: "Invitation") { ctx, r in invitation(ctx, r, photo, v) }
        case .calendar:
            let f = DateFormatter()
            f.dateFormat = "MMMM yyyy"
            guard let v = ask(L.t("calendar"), fields: [(L.t("calendarMonth"), f.string(from: Date()))], parent: parent)
            else { return }
            let month = f.date(from: v[0]) ?? Date()
            render(size: NSSize(width: 612, height: 792), base: "Calendar") { ctx, r in calendar(ctx, r, photo, month) }
        }
    }

    // MARK: dialog

    private static func ask(_ title: String, fields: [(String, String)], parent: NSWindow?) -> [String]? {
        let a = NSAlert()
        a.messageText = title
        a.addButton(withTitle: L.t("ok"))
        a.addButton(withTitle: L.t("cancel"))
        let h = CGFloat(fields.count) * 30
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: h))
        var boxes: [NSTextField] = []
        for (i, f) in fields.enumerated() {
            let y = h - CGFloat(i + 1) * 30 + 4
            let lab = NSTextField(labelWithString: f.0)
            lab.frame = NSRect(x: 0, y: y + 2, width: 80, height: 18)
            lab.alignment = .right
            v.addSubview(lab)
            let tf = NSTextField(string: f.1)
            tf.frame = NSRect(x: 86, y: y, width: 230, height: 22)
            v.addSubview(tf)
            boxes.append(tf)
        }
        a.accessoryView = v
        a.window.initialFirstResponder = boxes.first
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return boxes.map { $0.stringValue }
    }

    // MARK: rendering

    private static func render(size: NSSize, base: String, draw: (CGContext, CGRect) -> Void) {
        let url = Imaging.uniqueURL(in: Imaging.picturesFolder, base: "\(base) \(Imaging.timestamp())", ext: "pdf")
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
        ctx.beginPDFPage(nil)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        draw(ctx, box)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        NSWorkspace.shared.open(url)
    }

    private static func font(_ names: [String], _ size: CGFloat) -> NSFont {
        for n in names { if let f = NSFont(name: n, size: size) { return f } }
        return NSFont.boldSystemFont(ofSize: size)
    }

    private static func text(_ s: String, _ r: CGRect, _ f: NSFont, _ c: NSColor, align: NSTextAlignment = .center) {
        let p = NSMutableParagraphStyle()
        p.alignment = align
        (s as NSString).draw(in: r, withAttributes: [.font: f, .foregroundColor: c, .paragraphStyle: p])
    }

    /// Photo with a white border and drop shadow, slightly tilted.
    private static func polaroid(_ ctx: CGContext, _ img: CGImage, center: CGPoint, width: CGFloat, angle: CGFloat) {
        let h = width * CGFloat(img.height) / CGFloat(img.width)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        let frame = CGRect(x: -width / 2 - 10, y: -h / 2 - 28, width: width + 20, height: h + 38)
        ctx.setShadow(offset: CGSize(width: 3, height: -4), blur: 8,
                      color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(frame)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: -width / 2, y: -h / 2 - 18, width: width, height: h))
        ctx.restoreGState()
    }

    private static func confetti(_ ctx: CGContext, _ r: CGRect, seed: Int) {
        var g = UInt64(seed * 2654435761 % 1000003 + 7)
        func rnd() -> CGFloat { g = g &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(g >> 33) / CGFloat(1 << 31) }
        let colors: [NSColor] = [.systemPink, .systemYellow, .systemTeal, .systemOrange, .systemPurple, .systemGreen]
        for i in 0..<60 {
            ctx.setFillColor(colors[i % colors.count].withAlphaComponent(0.8).cgColor)
            let s = 4 + rnd() * 7
            let x = r.minX + rnd() * r.width, y = r.minY + rnd() * r.height
            if i % 2 == 0 { ctx.fillEllipse(in: CGRect(x: x, y: y, width: s, height: s)) }
            else { ctx.fill(CGRect(x: x, y: y, width: s * 0.6, height: s * 1.6)) }
        }
    }

    private static func card(_ ctx: CGContext, _ r: CGRect, _ img: CGImage, _ msg: String) {
        let bg = NSGradient(starting: NSColor(srgbRed: 1, green: 0.95, blue: 0.85, alpha: 1),
                            ending: NSColor(srgbRed: 0.98, green: 0.82, blue: 0.86, alpha: 1))
        bg?.draw(in: r, angle: 90)
        confetti(ctx, r, seed: msg.count + 3)
        polaroid(ctx, img, center: CGPoint(x: r.width * 0.33, y: r.height * 0.52), width: 230, angle: -0.06)
        text(msg, CGRect(x: r.width * 0.6, y: r.height * 0.3, width: r.width * 0.37, height: r.height * 0.45),
             font(["MarkerFelt-Wide", "ChalkboardSE-Bold", "Noteworthy-Bold"], 34),
             NSColor(srgbRed: 0.75, green: 0.1, blue: 0.35, alpha: 1))
    }

    private static func invitation(_ ctx: CGContext, _ r: CGRect, _ img: CGImage, _ v: [String]) {
        NSColor(srgbRed: 0.93, green: 0.97, blue: 1, alpha: 1).setFill()
        r.fill()
        confetti(ctx, r, seed: v.joined().count)
        text(L.t("youreInvited"), CGRect(x: 10, y: r.height - 78, width: r.width - 20, height: 60),
             font(["MarkerFelt-Wide", "ChalkboardSE-Bold"], 40), NSColor.systemBlue)
        polaroid(ctx, img, center: CGPoint(x: r.width / 2, y: r.height * 0.56), width: 250, angle: 0.04)
        let labels = [L.t("inviteWhat"), L.t("inviteWhen"), L.t("inviteWhere")]
        for i in 0..<min(3, v.count) {
            let y = 110 - CGFloat(i) * 32
            text(labels[i], CGRect(x: 20, y: y, width: 80, height: 26), font(["AvenirNext-DemiBold"], 15),
                 .darkGray, align: .right)
            text(v[i], CGRect(x: 108, y: y, width: r.width - 128, height: 26), font(["AvenirNext-Medium"], 17),
                 .black, align: .left)
        }
    }

    private static func calendar(_ ctx: CGContext, _ r: CGRect, _ img: CGImage, _ month: Date) {
        NSColor.white.setFill()
        r.fill()
        // photo across the top half
        let top = CGRect(x: 36, y: r.height * 0.5, width: r.width - 72, height: r.height * 0.5 - 36)
        ctx.saveGState()
        ctx.clip(to: top)
        let scale = max(top.width / CGFloat(img.width), top.height / CGFloat(img.height))
        let iw = CGFloat(img.width) * scale, ih = CGFloat(img.height) * scale
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: top.midX - iw / 2, y: top.midY - ih / 2, width: iw, height: ih))
        ctx.restoreGState()

        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month], from: month)
        guard let first = cal.date(from: comps),
              let days = cal.range(of: .day, in: .month, for: first) else { return }
        let f = DateFormatter()
        f.dateFormat = "MMMM yyyy"
        text(f.string(from: first), CGRect(x: 36, y: r.height * 0.5 - 52, width: r.width - 72, height: 40),
             font(["AvenirNext-Bold"], 28), .black)
        let weekdays = f.veryShortStandaloneWeekdaySymbols ?? ["S", "M", "T", "W", "T", "F", "S"]
        let gridTop = r.height * 0.5 - 70
        let cw = (r.width - 72) / 7, chh: CGFloat = 50
        for (i, d) in weekdays.enumerated() {
            text(d, CGRect(x: 36 + CGFloat(i) * cw, y: gridTop - 16, width: cw, height: 16),
                 font(["AvenirNext-DemiBold"], 11), .gray)
        }
        let offset = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        ctx.setStrokeColor(NSColor(white: 0.85, alpha: 1).cgColor)
        ctx.setLineWidth(0.5)
        for day in days {
            let k = day - 1 + offset
            let col = k % 7, row = k / 7
            let cell = CGRect(x: 36 + CGFloat(col) * cw, y: gridTop - 22 - CGFloat(row + 1) * chh, width: cw, height: chh)
            ctx.stroke(cell)
            text("\(day)", CGRect(x: cell.minX + 4, y: cell.maxY - 20, width: cw - 8, height: 18),
                 font(["AvenirNext-Medium"], 13), col == 0 ? .systemRed : .black, align: .left)
        }
    }
}
