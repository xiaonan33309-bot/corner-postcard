import Foundation

/// Default messages for photos of people. They speak of the place and the mood only: the message model, shown a
/// face, writes about how the person looks, which nobody wants on a postcard. The lines fit any photo of their
/// setting, so none names a thing the photo may not have. Pure Swift, so it is tested without the models.
enum PlaceWords {
    enum Setting: CaseIterable { case anywhere, outdoors, night }

    /// People count from this share of the photo's height. Smaller ones are passers-by in a view of a place.
    static let faceHeight = 0.06, bodyHeight = 0.4

    /// Whether the photo is of people, from the boxes found in it (0 to 1 of the photo).
    static func isOfPeople(faces: [CGRect], bodies: [CGRect]) -> Bool {
        faces.contains { $0.height >= faceHeight } || bodies.contains { $0.height >= bodyHeight }
    }

    /// Whether a message from the model speaks of someone in the photo or of how they look. It then saw a person
    /// that the boxes missed: one from behind, or one in a drawing.
    static func speaksOfPerson(_ text: String) -> Bool {
        let rest = notPeople.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
        if people.contains(where: rest.contains) { return true }
        // An animal's eyes may be mentioned. "它" further on can be anything, so it tells only at the start.
        let isOfAnimal = rest.hasPrefix("它") || animals.contains(where: rest.contains)
        return !isOfAnimal && looks.contains(where: rest.contains)
    }

    private static let notPeople = ["其他", "吉他", "雪人", "稻草人"]
    private static let people = ["他", "她", "那人", "男人", "女人", "老人", "孩", "姑娘", "小伙", "男生", "女生"]
    private static let animals = ["猫", "狗", "鸟", "鹿", "马儿", "牛", "羊", "兔", "鸭", "鹅"]
    private static let looks = ["脸", "眼睛", "眼镜", "镜片", "眼神", "眼角", "眉", "鼻", "嘴", "唇", "牙", "额头", "下巴",
                                "头发", "发丝", "发梢", "胡子", "胡须", "皱纹", "笑纹", "皮肤", "身材", "衣服", "衣领", "领口",
                                "领带", "袖口", "外套", "帽子"]

    /// A line for the setting, other than `last`, so that "换一句" always changes the text.
    static func line<R: RandomNumberGenerator>(for setting: Setting, after last: String? = nil, using random: inout R) -> String {
        let own = setting == .anywhere ? [] : lines(for: setting)
        return (own + lines(for: .anywhere)).filter { $0 != last }.randomElement(using: &random)!
    }

    static func lines(for setting: Setting) -> [String] {
        switch setting {
        case .anywhere: [
            "今天走到这里，脚步自己慢了下来。没有要紧的事，只想告诉你一声。",
            "这个地方待着很安心。我把这一刻收好，寄一份给你。",
            "在这里停了一会儿，什么也没赶。心里轻轻的，像刚放下一件行李。",
            "这里没有什么大事，平平常常。可是待着待着，就高兴起来了。",
            "来的时候没想太多，要走了倒有些舍不得。这地方，我记下了。",
            "时间在这里走得慢一点。我也不催它，由着它把这一天慢慢用完。",
            "今天心里很静，像一杯放稳了的水。这个地方，值得写一张明信片。",
            "路过的地方很多，愿意停下来的不多。这里算一个，先替你记着。",
            "这一天没有白过，有这个地方，还有这点好心情。分你一半。",
            "说不出这里哪里好，只是不想马上走。等你有空，也来待一会儿。",
            "出门时没有打算，走到这里正好。心里轻了，话也就少了。",
            "这里的一切都不着急。我跟着慢了半天，觉得这样也很好。",
        ]
        case .outdoors: [
            "天很宽，路也还长。走到这里歇一歇，心里的事一件一件都轻了。",
            "在外面走了一阵，心也跟着敞开了。这里的好，我先替你收着。",
            "出来走走是对的。到了这里，才想起自己很久没有这样闲过。",
            "今天的路走得很慢，慢得刚刚好。到了这里，就想写几句给你。",
            "外面比屋里宽，心也跟着宽了些。这样的一天，适合寄给远处的你。",
            "走到这里，忽然不想再往前赶了。天在上面，我在下面，都很自在。",
        ]
        case .night: [
            "天黑下来，心反倒静了。我不急着回去，想在这里多待一会儿。",
            "夜里的这个地方，把白天的事都推远了。心里只剩一点暖。",
            "今晚走到这里，一天可以好好收尾了。你那边，也早点歇着。",
            "这一晚没什么特别，就是舒服。我把它写下来，免得明天忘了。",
            "夜深了一点，话也少了一点。有这个地方陪着，倒不觉得冷清。",
            "夜色落下来，路就显得短了。我慢慢走，想把这一晚走得长一点。",
        ]
        }
    }
}
