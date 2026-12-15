import AlloyApp
import ChillItCore
import Foundation

enum OPWorkspaceView: String, CaseIterable {
    case table = "Table", kanban = "Kanban", gantt = "Gantt"
}

private final class PlanningCanvas: Widget {
    var extent = CGSize.zero
    override func sizeThatFits(_ proposed: CGSize) -> CGSize { extent }
}

private final class PlanningItem: Widget {
    var open: () -> Void = {}
    var drop: ((CGPoint) -> Void)?
    private let highlight = RectangleWidget()
    private var start = CGPoint.zero
    private var origin = CGPoint.zero
    private var moving = false

    override init() {
        super.init()
        cursor = .pointingHand
        highlight.isHitTestVisible = false
        highlight.zIndex = 2
        highlight.cornerRadius = 7
        highlight.color = .zero
        addChild(highlight)
    }
    override func layoutSubviews() {
        highlight.frame = bounds
        super.layoutSubviews()
    }
    override var wantsHover: Bool { true }
    override func hoverBegan() {
        let c = theme.accent
        highlight.color = SIMD4(c.x,c.y,c.z,0.08)
    }
    override func hoverEnded() { highlight.color = .zero }
    override var preventsScrollSteal: Bool { drop != nil }
    override func touchBegan(at point: CGPoint) -> Bool {
        origin = frame.origin
        start = point
        return true
    }
    override func touchMoved(at point: CGPoint) -> Bool {
        guard drop != nil else { return true }
        let x = frame.minX + point.x - start.x
        let y = frame.minY + point.y - start.y
        if moving || abs(x-origin.x) + abs(y-origin.y) > 6 {
            moving = true
            zIndex = 10
            frame.origin = CGPoint(x: x, y: y)
            setNeedsLayout()
        }
        return true
    }
    override func touchCancelled() {
        moving = false
        zIndex = 0
        frame.origin = origin
        setNeedsLayout()
    }
    override func touchEnded(at point: CGPoint) -> Bool {
        if moving {
            let target = CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
            touchCancelled()
            drop?(target)
        } else if bounds.contains(point) { open() }
        return true
    }
}

/// Both views share the same page, selection and editor as the task table.
final class OPPlanningView: Widget {
    private let header = ScrollViewWidget()
    private let scroll = ScrollViewWidget()
    private let strip = PlanningCanvas()
    private let body = PlanningCanvas()
    private let font: TextRenderer
    private let bold: TextRenderer
    private let headerH: CGFloat = 44
    var onScroll: ((CGPoint) -> Void)?

    func restorePosition(_ offset: CGPoint) {
        scroll.contentOffset = offset
        layout()
    }

    init(font: TextRenderer, bold: TextRenderer) {
        self.font = font
        self.bold = bold
        super.init()
        header.axes = .horizontal
        header.showsHorizontalIndicator = false
        header.isHitTestVisible = false
        header.setContent(strip)
        scroll.axes = .both
        scroll.setContent(body)
        scroll.onContentOffsetChange = { [weak self] offset in
            self?.header.contentOffset = CGPoint(x: offset.x, y: 0)
            self?.onScroll?(offset)
        }
        addChild(header)
        addChild(scroll)
    }

    override func layoutSubviews() {
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerH)
        scroll.frame = CGRect(x: 0, y: headerH, width: bounds.width, height: max(0, bounds.height-headerH))
        scroll.layout()
        header.layout()
    }

    private func box(_ host: Widget, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                     _ color: SIMD4<Float>, _ radius: Float = 0) {
        let view = RectangleWidget()
        view.isHitTestVisible = false
        view.frame = CGRect(x: x,y: y,width: w,height: h)
        view.cornerRadius = radius
        view.color = color
        host.addChild(view)
    }

    private enum Alignment { case left, center, right }

    private func text(_ host: Widget, _ value: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat,
                      _ color: SIMD4<Float>, _ size: Float = 12, strong: Bool = false, wrap: Bool = false, alignment: Alignment = .left) {
        let label = TextWidget(textRenderer: strong ? bold : font)
        label.isHitTestVisible = false
        label.fontSize = size
        label.color = color
        label.clipsToBounds = true
        label.wrapsContent = wrap
        label.frame = CGRect(x: x,y: y,width: max(1,w),height: wrap ? 38 : 20)
        if wrap {
            // Keep complete lines and leave space for the ellipsis on long subjects.
            label.string = value
            let limit = CGSize(width: max(1,w), height: .greatestFiniteMagnitude)
            if label.layoutSize(limit).height > 38 {
                var lo = 0, hi = value.count
                while lo < hi {
                    let mid = (lo + hi + 1) / 2
                    label.string = String(value.prefix(mid)) + "…"
                    if label.layoutSize(limit).height <= 38 { lo = mid } else { hi = mid - 1 }
                }
                label.string = String(value.prefix(lo)).trimmingCharacters(in: .whitespaces) + "…"
            }
        } else {
            label.setString(value, truncatingTo: max(1,w))
            if alignment != .left {
                let width = min(w, ceil(label.width(of: label.string)))
                let inset = alignment == .center ? ((w - width) / 2).rounded() : w - width
                if alignment == .center { label.verticalAlign = .inkBounds }
                label.frame = CGRect(x: x + inset, y: y, width: width, height: 20)
            }
        }
        host.addChild(label)
    }

    private func item(_ task: OPTask, _ frame: CGRect, _ open: @escaping (Int) -> Void) -> PlanningItem {
        let row = PlanningItem()
        row.frame = frame
        row.accessibilityLabel = "#\(task.id) " + task.subject
        row.open = { open(task.id) }
        body.addChild(row)
        return row
    }

    func kanban(_ tasks: [OPTask], statuses: [OPChoice], selected: Int?, open: @escaping (Int) -> Void,
                move: @escaping (Int, Int) -> Void) {
        let p = ChillPalette.of(theme)
        var seen = Set<Int>()
        let catalog = (statuses + tasks.map { $0.links["status"] ?? OPChoice(0,"No status") })
            .filter { seen.insert($0.id).inserted }
        let byStatus = Dictionary(grouping: tasks) { $0.links["status"]?.id ?? 0 }
        let lanes = catalog.filter { byStatus[$0.id] != nil } + catalog.filter { byStatus[$0.id] == nil }
        let pitch = min(344, max(220, floor((bounds.width+10)/CGFloat(max(1,lanes.count)))))
        let laneW = pitch-10, cardW = laneW-12
        let height = max(bounds.height-headerH-8, CGFloat(byStatus.values.map(\.count).max() ?? 0)*170+12)
        strip.extent = CGSize(width: pitch*CGFloat(lanes.count)-10, height: headerH)
        body.extent = CGSize(width: strip.extent.width,height: height)
        for (i,status) in lanes.enumerated() {
            let x = CGFloat(i)*pitch
            let style = OPVisualStyle.statusBadge(for: status.name, theme: theme)
            let group = byStatus[status.id] ?? []
            box(strip,x,0,laneW,40,p.islandAlt,7)
            box(strip,x+12,16,8,8,style.dot,4)
            text(strip,status.name,x+28,10,laneW-74,p.text,13,strong: true)
            box(strip,x+laneW-37,9,28,22,style.fill,8)
            text(strip,String(group.count),x+laneW-37,10,28,style.text,12,strong: true,alignment: .center)
            box(body,x,0,laneW,height,p.islandAlt,8)
            if group.isEmpty { text(body,"No tasks on this page",x+16,20,laneW-32,p.textMuted) }
            for (n,task) in group.enumerated() {
                let row = item(task, CGRect(x:x+6,y:CGFloat(n)*170+6,width:cardW,height:162),open)
                row.drop = { idPoint in
                    guard idPoint.x >= 0, idPoint.y >= 0, idPoint.y < height else { return }
                    let index = Int(idPoint.x/pitch)
                    guard lanes.indices.contains(index), index != i, lanes[index].id > 0,
                          idPoint.x.truncatingRemainder(dividingBy: pitch) < laneW else { return }
                    move(task.id, lanes[index].id)
                }
                box(row,0,0,cardW,162,task.id == selected ? p.accent : p.border,8)
                box(row,1,1,cardW-2,160,p.island,7)
                let type = task.links["type"]?.name ?? "Task"
                text(row,type.uppercased(),12,7,cardW-86,OPVisualStyle.typeDotColor(for:type,theme:theme),10,strong:true)
                text(row,"#\(task.id)",cardW-70,7,58,p.textSecondary,11,alignment: .right)
                text(row,task.subject,12,30,cardW-24,p.text,13,strong:true,wrap:true)
                text(row,task.project.name,12,68,cardW-24,p.textSecondary,11)
                let priority = task.links["priority"]?.name ?? "—"
                text(row,priority,12,92,cardW-106,OPVisualStyle.priorityColor(for:priority,theme:theme),11,strong:true)
                text(row,opDisplayDates(task.due),cardW-86,92,74,p.textSecondary,11,alignment: .right)
                box(row,12,116,cardW-24,3,p.border,1)
                if let percent = task.percentageDone, percent > 0 {
                    box(row,12,116,(cardW-24)*CGFloat(min(100,percent))/100,3,style.dot,1)
                }
                let person = task.links["assignee"]?.name
                box(row,12,129,22,22,person.map(opAvatarColor(for:)) ?? p.textMuted,11)
                text(row,person.map(opInitials(for:)) ?? "–",12,130,22,p.onAccent,9,strong:true,alignment: .center)
                text(row,person ?? "Unassigned",41,130,cardW-109,p.textSecondary,11)
                if let points = task.storyPoints { text(row,"\(points) SP",cardW-62,130,50,p.text,11,strong:true,alignment: .right) }
            }
        }
        layout()
    }

    func gantt(_ tasks: [OPTask], selected: Int?, open: @escaping (Int) -> Void) {
        let p = ChillPalette.of(theme)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = cal
        fmt.dateFormat = "yyyy-MM-dd"
        let dates = tasks.map { (fmt.date(from:$0.startDate),fmt.date(from:$0.due)) }
        let all = dates.flatMap { [$0.0,$0.1].compactMap { $0 } }
        let today = cal.startOfDay(for: Date())
        let first = all.min() ?? today
        func day(_ date: Date) -> Int { cal.dateComponents([.day],from:first,to:date).day ?? 0 }
        let count = max(14,day(all.max() ?? today)+1)
        let left = min(332,max(220,(bounds.width*0.34).rounded()))
        let step = max((bounds.width-left)/CGFloat(count),min(26,1260/CGFloat(count)))
        let width = left+step*CGFloat(count)
        let rowH: CGFloat = 54
        let height = CGFloat(tasks.count)*rowH
        strip.extent = CGSize(width:width,height:headerH)
        body.extent = CGSize(width:width,height:height+10)
        box(strip,0,0,width,headerH,p.islandAlt,6)
        text(strip,"TASK  /  SCHEDULE",12,12,left-20,p.textSecondary,11,strong:true)
        let interval = max(1,Int(ceil(76/step)))
        fmt.dateFormat = "yyyy.MM.dd"
        for n in stride(from:0,to:count,by:interval) {
            guard let d = cal.date(byAdding:.day,value:n,to:first) else { continue }
            let x = left + CGFloat(n)*step
            box(body,x,0,1,height,p.border)
            if width-x >= 65 { text(strip,fmt.string(from:d),x+5,12,74,p.textSecondary,11,strong:true) }
        }
        if step >= 12 {
            for n in 0..<count {
                if let d = cal.date(byAdding:.day,value:n,to:first),cal.isDateInWeekend(d) {
                    box(body,left+CGFloat(n)*step,0,step,height,SIMD4(0.85,0.2,0.27,0.045))
                }
            }
        }
        for (i,task) in tasks.enumerated() {
            let row = item(task,CGRect(x:0,y:CGFloat(i)*rowH,width:width,height:rowH),open)
            if task.id == selected { box(row,0,0,width,rowH,SIMD4(0.25,0.5,1,0.07)) }
            box(row,0,rowH-1,width,1,p.border)
            text(row,"#\(task.id)  "+task.subject,10,5,left-22,p.text,12,strong:true)
            let (start,end) = dates[i]
            let range = [task.startDate,task.due].map { $0.isEmpty ? "—" : opDisplayDates($0) }
            text(row,range.joined(separator:"  →  "),10,27,left-22,p.textSecondary,11)
            guard let a = start ?? end, let b = end ?? start, a <= b else {
                text(row,start == nil && end == nil ? "Unscheduled" : "Check dates",left+12,17,140,p.textMuted)
                continue
            }
            let style = OPVisualStyle.statusBadge(for:task.links["status"]?.name ?? "",theme:theme)
            let x = min(width-5, left + CGFloat(day(a))*step)
            let span = min(width-x,max(5,CGFloat(day(b)-day(a)+1)*step))
            let progress = max(0,min(100,task.percentageDone ?? 0))
            box(row,x,15,span,24,style.fill,6)
            box(row,x,15,span,3,style.dot,1)
            if progress > 0 { box(row,x,36,span*CGFloat(progress)/100,3,style.dot,1) }
            if span >= 50 {
                let title = (task.links["status"]?.name ?? "") + (task.percentageDone == nil ? "" : "  ·  \(progress)%")
                text(row,title,x+7,17,span-12,style.text,11,strong:true)
            }
        }
        if (0..<count).contains(day(today)) {
            let x = left+(CGFloat(day(today))+0.5)*step
            box(body,x,0,2,height,p.accent,1)
            box(strip,x-3,36,8,8,p.accent,4)
        }
        layout()
    }
}
