import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// Pages as papers lay them out, each with a figure whose place is known: what a figure tour cuts out (CHAT-20) is
/// compared with it. Drawn with Core Text, so that the words are read back from the PDF as they are from a paper's.
struct FigurePage: Sendable {
    var name: String
    var figure: String
    var anchors: [[String]]
    /// The whole drawing, in points from the bottom left of the page as it is shown.
    var drawing: CGRect
    /// What must not be in the picture: body text, the caption, the running head, another figure.
    var others: [CGRect]
    var size = CGSize(width: 612, height: 792)
    /// The page that has the figure (1-based); `asked`: the one the agent named.
    var page = 1
    var asked = 1
    var rotation = 0
    var draw: [@Sendable (Pen) -> Void]

    /// Draws text and boxes in page coordinates.
    struct Pen {
        let context: CGContext

        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 10, font: String = "Times-Roman", centered: Bool = false) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil)]))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: centered ? x - width / 2 : x, y: y)
            CTLineDraw(line, context)
        }

        func box(_ rect: CGRect, _ label: String, size: CGFloat = 9) {
            context.setStrokeColor(gray: 0.1, alpha: 1)
            context.stroke(rect, width: 1)
            text(label, rect.midX, rect.midY - 3, size: size, font: "Helvetica", centered: true)
        }

        func line(_ from: CGPoint, _ to: CGPoint) {
            context.setStrokeColor(gray: 0.1, alpha: 1)
            context.strokeLineSegments(between: [from, to])
        }

        /// A picture without words.
        func picture(_ rect: CGRect) {
            context.setFillColor(red: 0.35, green: 0.5, blue: 0.7, alpha: 1)
            context.fill(rect)
        }

        /// A paragraph that fills `rect`, line by line.
        func body(_ rect: CGRect, size: CGFloat = 10, saying: [String] = []) {
            let words = ("the proposed model is trained on a large corpus of annotated samples and the results show that additional layers improve "
                + "accuracy while the glossary of terms remains unchanged across all of the experiments that we have conducted in this section").split(separator: " ").map(String.init)
            let font = CTFontCreateWithName("Times-Roman" as CFString, size, nil)
            var index = 0, row = 0, y = rect.maxY - size
            while y > rect.minY {
                var line = row < saying.count ? saying[row] : ""
                while true {
                    let next = line.isEmpty ? words[index % words.count] : line + " " + words[index % words.count]
                    let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: next, attributes: [
                        NSAttributedString.Key(kCTFontAttributeName as String): font])), nil, nil, nil)
                    if width > rect.width { break }
                    line = next
                    index += 1
                }
                text(line, rect.minX, y, size: size)
                y -= size * 1.2
                row += 1
            }
        }
    }

    func write(to url: URL) throws {
        // A turned page is drawn turned back, as a paper's sideways page is.
        var box = CGRect(origin: .zero, size: rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width))
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        for draw in self.draw {
            context.beginPDFPage(nil)
            if rotation == 90 {
                context.translateBy(x: box.width, y: 0)
                context.rotate(by: .pi / 2)
            }
            draw(Pen(context: context))
            context.endPDFPage()
        }
        context.closePDF()
        guard rotation != 0, let document = PDFDocument(url: url) else { return }
        for index in 0..<document.pageCount { document.page(at: index)?.rotation = rotation }
        document.write(to: url)
    }

    // MARK: The pages

    /// A flow chart across the page at its top, under a running head, with a short centred caption (issue 44).
    static let wideUnderRunningHead: FigurePage = {
        let drawing = CGRect(x: 60, y: 470, width: 490, height: 260)
        return FigurePage(name: "wide-running-head", figure: "Fig. 3", anchors: [["General FE Model"], ["Extract Matrices"], ["Compute Normal Modes"], ["Dynamic Condensation"]],
                          drawing: drawing, others: [CGRect(x: 60, y: 748, width: 490, height: 14), CGRect(x: 200, y: 440, width: 230, height: 14), CGRect(x: 60, y: 80, width: 490, height: 340)], draw: [{ pen in
            pen.text("J. Fan et al.", 60, 752, size: 8)
            pen.text("Aerospace Science and Technology 150 (2026) 1092", 360, 752, size: 8)
            pen.box(CGRect(x: 250, y: 695, width: 120, height: 34), "General FE Model")
            for (x, label) in [(CGFloat(61), "Contact Elem."), (190, "Extract Matrices"), (320, "Compute Normal Modes"), (449, "Static Modes")] {
                pen.box(CGRect(x: x, y: 600, width: 100, height: 40), label, size: 8)
            }
            pen.picture(CGRect(x: 70, y: 520, width: 50, height: 50))
            pen.picture(CGRect(x: 480, y: 520, width: 60, height: 50))
            pen.box(CGRect(x: 240, y: 471, width: 140, height: 34), "Dynamic Condensation")
            pen.line(CGPoint(x: 310, y: 695), CGPoint(x: 310, y: 640))
            pen.text("Fig. 3. Flowchart of the proposed method.", 306, 443, size: 9, centered: true)
            pen.body(CGRect(x: 60, y: 80, width: 490, height: 340))
        }])
    }()

    /// A figure in the left of two columns 12 points apart (IEEE), text above it and beside it.
    static let oneOfTwoColumns: FigurePage = {
        FigurePage(name: "one-column", figure: "Figure 1", anchors: [["Encoder"], ["Decoder"], ["Add"]],
                   drawing: CGRect(x: 48, y: 400, width: 252, height: 150),
                   others: [CGRect(x: 48, y: 575, width: 252, height: 160), CGRect(x: 312, y: 80, width: 252, height: 655), CGRect(x: 48, y: 80, width: 252, height: 315)], draw: [{ pen in
            // The words of the labels are in the text too, "Add" within a longer word.
            pen.body(CGRect(x: 48, y: 575, width: 252, height: 160), saying: ["As Fig. 1. shows, the encoder is", "followed by a decoder; see Figure 12"])
            pen.body(CGRect(x: 312, y: 80, width: 252, height: 655))
            pen.box(CGRect(x: 49, y: 510, width: 110, height: 39), "Encoder")
            pen.box(CGRect(x: 189, y: 510, width: 110, height: 39), "Decoder")
            pen.box(CGRect(x: 120, y: 440, width: 60, height: 30), "Add")
            pen.picture(CGRect(x: 49, y: 401, width: 250, height: 20))
            pen.text("Figure 1. Overview of the model.", 48, 384, size: 9)
            pen.body(CGRect(x: 48, y: 80, width: 252, height: 290), saying: ["Figure 12 is in the appendix, where"])
        }])
    }()

    /// Across both columns, the labels only in the middle; the drawing goes much higher than its labels.
    static let tall: FigurePage = {
        FigurePage(name: "tall", figure: "Figure 4", anchors: [["Fusion"], ["Softmax"]], drawing: CGRect(x: 60, y: 260, width: 490, height: 440),
                   others: [CGRect(x: 60, y: 60, width: 490, height: 160)], draw: [{ pen in
            for row in 0..<4 {
                for column in 0..<4 { pen.picture(CGRect(x: 60 + CGFloat(column) * 130, y: 400 + CGFloat(row) * 78, width: 100, height: 66)) }
            }
            pen.box(CGRect(x: 230, y: 330, width: 120, height: 40), "Fusion")
            pen.box(CGRect(x: 230, y: 261, width: 120, height: 40), "Softmax")
            pen.text("Figure 4: Qualitative results.", 306, 236, size: 9, centered: true)
            pen.body(CGRect(x: 60, y: 60, width: 490, height: 160))
        }])
    }()

    /// A Chinese paper: "图2" with no space, its caption without a full stop.
    static let chinese: FigurePage = {
        FigurePage(name: "chinese", figure: "图 2", anchors: [["特征提取"], ["融合模块"]], drawing: CGRect(x: 80, y: 420, width: 450, height: 130),
                   others: [CGRect(x: 60, y: 590, width: 490, height: 140), CGRect(x: 60, y: 80, width: 490, height: 290)], draw: [{ pen in
            func body(_ rect: CGRect, first: String) {
                var y = rect.maxY - 10
                var index = 0
                while y > rect.minY {
                    pen.text(index == 0 ? first : "本文提出的方法在多个公开数据集上取得了优于现有方法的结果并且在消融实验中验证了各个部分的有效性", rect.minX, y, size: 10, font: "PingFangSC-Regular")
                    y -= 14
                    index += 1
                }
            }
            body(CGRect(x: 60, y: 590, width: 490, height: 140), first: "整体结构如图2所示，首先进行特征提取，然后经过融合模块得到最终的表示并且在多个数据集上进行了验证")
            for (x, label) in [(CGFloat(81), "输入图像"), (235, "特征提取"), (389, "融合模块")] {
                let box = CGRect(x: x, y: 480, width: 140, height: 69)
                pen.box(box, "")
                pen.text(label, box.midX, box.midY - 4, size: 11, font: "PingFangSC-Regular", centered: true)
            }
            pen.picture(CGRect(x: 81, y: 421, width: 440, height: 30))
            pen.text("图2 方法流程", 306, 395, size: 9, font: "PingFangSC-Regular", centered: true)
            body(CGRect(x: 60, y: 80, width: 490, height: 290), first: "实验部分说明如下，所有模型均使用相同的训练设置并且在相同的硬件环境下进行测试以保证公平的比较")
        }])
    }()

    /// The caption above the drawing.
    static let captionAbove: FigurePage = {
        FigurePage(name: "caption-above", figure: "Figure 5", anchors: [["Planner"], ["Executor"]], drawing: CGRect(x: 120, y: 420, width: 380, height: 140),
                   others: [CGRect(x: 60, y: 620, width: 490, height: 110), CGRect(x: 60, y: 80, width: 490, height: 310)], draw: [{ pen in
            pen.body(CGRect(x: 60, y: 620, width: 490, height: 110))
            pen.text("Figure 5. The agent's two stages.", 306, 580, size: 9, centered: true)
            pen.box(CGRect(x: 121, y: 480, width: 150, height: 79), "Planner")
            pen.box(CGRect(x: 349, y: 480, width: 150, height: 79), "Executor")
            pen.picture(CGRect(x: 121, y: 421, width: 378, height: 30))
            pen.body(CGRect(x: 60, y: 80, width: 490, height: 310))
        }])
    }()

    /// Two figures one above the other, each with a short caption; the lower one is asked for.
    static let underAnother: FigurePage = {
        FigurePage(name: "under-another", figure: "Figure 7", anchors: [["Retriever"], ["Generator"]], drawing: CGRect(x: 100, y: 330, width: 410, height: 110),
                   others: [CGRect(x: 100, y: 480, width: 410, height: 240), CGRect(x: 60, y: 80, width: 490, height: 200)], draw: [{ pen in
            pen.picture(CGRect(x: 100, y: 510, width: 410, height: 200))
            pen.text("Figure 6. Loss.", 306, 485, size: 9, centered: true)
            pen.box(CGRect(x: 101, y: 331, width: 160, height: 108), "Retriever")
            pen.box(CGRect(x: 349, y: 331, width: 160, height: 108), "Generator")
            pen.text("Figure 7. Retrieval.", 306, 305, size: 9, centered: true)
            pen.body(CGRect(x: 60, y: 80, width: 490, height: 200))
        }])
    }()

    /// A picture without words, over its caption in the right column.
    static let withoutWords: FigurePage = {
        FigurePage(name: "without-words", figure: "Fig. 2", anchors: [["Not printed"]], drawing: CGRect(x: 320, y: 560, width: 230, height: 90),
                   others: [CGRect(x: 48, y: 80, width: 252, height: 655), CGRect(x: 312, y: 675, width: 252, height: 60), CGRect(x: 312, y: 80, width: 252, height: 440)], draw: [{ pen in
            pen.body(CGRect(x: 48, y: 80, width: 252, height: 655))
            pen.body(CGRect(x: 312, y: 675, width: 252, height: 60))
            pen.picture(CGRect(x: 320, y: 560, width: 230, height: 90))
            pen.text("Fig. 2 Photograph of the test rig", 320, 540, size: 9)
            pen.body(CGRect(x: 312, y: 80, width: 252, height: 440))
        }])
    }()

    /// The agent names the page printed on the paper, not the PDF's.
    static let onAnotherPage: FigurePage = {
        var page = oneOfTwoColumns
        page.name = "another-page"
        page.page = 3
        page.asked = 1
        let text: @Sendable (Pen) -> Void = { pen in pen.body(CGRect(x: 48, y: 80, width: 516, height: 655), saying: ["Figure 1 gives an overview of the method and"]) }
        page.draw = [text, text] + page.draw
        return page
    }()

    /// A landscape figure on a page turned a quarter.
    static let sideways: FigurePage = {
        FigurePage(name: "sideways", figure: "Figure 8", anchors: [["Sensor"], ["Controller"], ["Actuator"]], drawing: CGRect(x: 80, y: 200, width: 630, height: 300),
                   others: [CGRect(x: 250, y: 160, width: 300, height: 16)], size: CGSize(width: 792, height: 612), rotation: 90, draw: [{ pen in
            for (x, label) in [(CGFloat(81), "Sensor"), (320, "Controller"), (559, "Actuator")] { pen.box(CGRect(x: x, y: 400, width: 150, height: 99), label) }
            pen.picture(CGRect(x: 81, y: 201, width: 628, height: 120))
            pen.text("Figure 8. The control loop in full.", 396, 165, size: 9, centered: true)
        }])
    }()

    /// In the right of a one-column page, the text running round it.
    static let wrapped: FigurePage = {
        FigurePage(name: "wrapped", figure: "Figure 9", anchors: [["Agent"], ["Environment"]], drawing: CGRect(x: 360, y: 480, width: 190, height: 120),
                   others: [CGRect(x: 60, y: 440, width: 285, height: 180), CGRect(x: 60, y: 630, width: 490, height: 100), CGRect(x: 60, y: 80, width: 490, height: 350)], draw: [{ pen in
            pen.body(CGRect(x: 60, y: 630, width: 490, height: 100))
            pen.body(CGRect(x: 60, y: 440, width: 285, height: 180))
            pen.box(CGRect(x: 361, y: 560, width: 188, height: 39), "Agent")
            pen.box(CGRect(x: 361, y: 481, width: 188, height: 39), "Environment")
            pen.line(CGPoint(x: 455, y: 520), CGPoint(x: 455, y: 560))
            pen.text("Figure 9: The loop.", 360, 460, size: 9)
            pen.body(CGRect(x: 60, y: 80, width: 490, height: 350))
        }])
    }()

    /// Rows of panels with captions of their own, on a page with line numbers in its margin and a page number.
    static let panels: FigurePage = {
        FigurePage(name: "panels", figure: "Figure 10", anchors: [["Baseline"], ["Ours"]], drawing: CGRect(x: 70, y: 298, width: 470, height: 332),
                   others: [CGRect(x: 60, y: 660, width: 490, height: 70), CGRect(x: 20, y: 60, width: 18, height: 680), CGRect(x: 60, y: 80, width: 490, height: 170)], draw: [{ pen in
            for number in 0..<56 { pen.text(String(format: "%03d", number), 24, 730 - CGFloat(number) * 12, size: 7) }
            pen.text("12", 306, 40, size: 9, centered: true)
            pen.body(CGRect(x: 60, y: 660, width: 490, height: 70))
            for (row, names) in [["(a) Input", "(b) Baseline"], ["(c) Ours", "(d) Ground truth"]].enumerated() {
                for (column, name) in names.enumerated() {
                    let x = 70 + CGFloat(column) * 240, y = 480 - CGFloat(row) * 165
                    pen.picture(CGRect(x: x, y: y, width: 230, height: 150))
                    pen.text(name, x + 115, y - 13, size: 9, centered: true)
                }
            }
            pen.text("Figure 10. Results on the test set. Best viewed in colour.", 306, 272, size: 9, centered: true)
            pen.body(CGRect(x: 60, y: 80, width: 490, height: 170))
        }])
    }()

    static let all = [wideUnderRunningHead, oneOfTwoColumns, tall, chinese, captionAbove, underAnother, withoutWords, onAnotherPage, sideways, wrapped, panels]
}
