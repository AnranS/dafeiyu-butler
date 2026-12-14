import Foundation

/// 壁纸分类。必应按标题里的词归类（中文、英文标题都看）；维基共享资源按精选图片（Featured pictures）的分类去搜；
/// 二次元按 Danbooru 的标签去搜。
public enum WallpaperTopic: String, CaseIterable, Codable, Sendable {
    /// 维基每日图片（只有维基那一页有）
    case daily
    case all, landscape, mountains, water, snow, sky, plants, animals, city, architecture, interior
    /// 二次元才有的：最近两个月最受欢迎的、单人少女、原创（不是同人）
    case popular, girl, original

    public var title: String {
        switch self {
        case .daily: return L("每日一图")
        case .all: return L("全部")
        case .landscape: return L("风光")
        case .mountains: return L("山峰")
        case .water: return L("水景")
        case .snow: return L("冰雪")
        case .sky: return L("星空")
        case .plants: return L("花木")
        case .animals: return L("动物")
        case .city: return L("城市")
        case .architecture: return L("建筑")
        case .interior: return L("室内")
        case .popular: return L("热门")
        case .girl: return L("少女")
        case .original: return L("原创")
        }
    }

    /// 必应那一页的分类（必应几乎没有室内图，也没有“每日一图”这个单独的分类：全部就是按日期排的）
    public static let bingTopics: [WallpaperTopic] = [.all, .landscape, .mountains, .water, .snow, .sky, .plants, .animals, .city, .architecture]
    /// 维基那一页的分类
    public static let commonsTopics: [WallpaperTopic] = [.daily, .all, .landscape, .mountains, .water, .snow, .sky, .plants, .animals, .city, .architecture, .interior]
    /// 二次元那一页的分类
    public static let animeTopics: [WallpaperTopic] = [.popular, .all, .landscape, .sky, .city, .snow, .plants, .girl, .original]

    /// 维基共享资源的搜索条件（尺寸条件另外加）。deepcat 连子分类一起搜
    public var commonsQuery: String? {
        switch self {
        case .daily, .popular, .girl, .original: return nil
        case .all: return "incategory:Featured_pictures_on_Wikimedia_Commons"
        case .landscape: return #"deepcat:"Featured pictures of landscapes""#
        case .mountains: return #"deepcat:"Featured pictures of mountains""#
        case .water: return #"deepcat:"Featured pictures of bodies of water""#
        // “雪”的精选分类很小，用全文搜 snow
        case .snow: return "incategory:Featured_pictures_on_Wikimedia_Commons snow"
        case .sky: return #"deepcat:"Featured pictures of astronomy""#
        case .plants: return #"deepcat:"Featured pictures of plants""#
        case .animals: return #"deepcat:"Featured pictures of animals""#
        case .city: return #"deepcat:"Featured pictures of cityscapes""#
        // 博物馆那一支下面是馆藏的画和雕塑，不是建筑，去掉
        case .architecture: return #"deepcat:"Featured pictures of buildings" -deepcat:"Featured pictures of museums""#
        case .interior: return #"deepcat:"Featured pictures of building interiors" -deepcat:"Featured pictures of museums""#
        }
    }

    /// Danbooru 的搜索条件（全年龄、尺寸条件另外加）。不登录最多同时搜两个标签（rating:、score: 这类条件不算）；
    /// 按分数排序只能配上时间范围（整个库按分数排会超时）
    public var danbooruQuery: String? {
        switch self {
        case .all: return "score:>=40"
        case .popular: return "age:<2months order:score"
        case .landscape: return "scenery score:>=15"
        case .sky: return "starry_sky score:>=10"
        case .city: return "cityscape score:>=10"
        case .snow: return "snow score:>=15"
        case .plants: return "flower no_humans score:>=10"
        case .girl: return "1girl solo score:>=40"
        case .original: return "original score:>=30"
        case .daily, .mountains, .water, .animals, .architecture, .interior: return nil
        }
    }
}

/// 按标题里的词给必应壁纸归类。中文按字串找（先去掉容易误判的地名，比如“罗马”里的“马”）；
/// 英文按整词找（sea 不会匹配到 seal），单数复数都算。
public enum WallpaperTopicMatcher {
    struct Words {
        var zh: [String]
        var en: [String]
        /// 先从中文标题里去掉的词（地名之类），免得误判
        var notZh: [String] = []
        /// 先从英文标题里去掉的词组（小写，比如 harbor seal 不算城市）
        var notEn: [String] = []
    }

    // 关键词表（搜索用的词，不翻译）
    static let table: [WallpaperTopic: Words] = [
        .mountains: Words(
            zh: ["山", "峰", "峡谷", "悬崖", "火山", "高原", "冰川", "岩石", "石林", "丘陵"], // l10n:keep
            en: ["mountain", "mount", "peak", "summit", "canyon", "cliff", "volcano", "volcanoes", "ridge", "alps", "himalaya", "himalayas",
                 "dolomites", "massif", "glacier", "butte", "mesa", "gorge", "rock formation", "rock formations", "matterhorn", "everest"],
            notZh: ["旧金山", "山羊", "山茶", "釜山", "佛山", "山东", "山西", "中山", "山猫", "山雀"]), // l10n:keep
        .water: Words(
            zh: ["海", "湖", "河", "江", "瀑布", "岛", "湾", "礁", "泉", "溪", "潟湖", "峡湾", "水", "浪"], // l10n:keep
            en: ["sea", "ocean", "lake", "river", "waterfall", "falls", "island", "bay", "coast", "coastline", "beach", "beaches",
                 "reef", "lagoon", "fjord", "shore", "cove", "pond", "creek", "stream", "wave", "underwater", "sea stack",
                 "estuary", "delta", "geyser", "hot spring", "loch", "atoll", "strait"],
            notZh: ["上海", "海德堡", "台湾", "冰岛", "江苏", "浙江", "黑龙江", "海报", "海拔", "水仙", "河马"]), // l10n:keep
        .snow: Words(
            zh: ["雪", "冰", "冬", "霜", "雾凇", "冰川", "极地", "南极", "北极"], // l10n:keep
            en: ["snow", "snowy", "ice", "icy", "glacier", "winter", "frozen", "frost", "frosty", "iceberg", "arctic", "antarctic",
                 "antarctica", "snowfall", "blizzard", "ice cave", "polar"],
            notZh: ["冰岛", "北极海鹦"]), // l10n:keep
        // 单独一个“星”太宽（威斯康星、海王星），英文的 star 也是（sea star、Christmas star），都只认词组
        .sky: Words(
            zh: ["星空", "星轨", "星光", "星河", "繁星", "星辰", "星星", "星座", "星云", "星系", "行星", "银河", "极光", "月亮", // l10n:keep
                 "满月", "月光", "月出", "月升", "月球", "夜空", "日食", "月食", "彗星", "流星", "天文", "宇宙"], // l10n:keep
            en: ["starry", "star trail", "stargazing", "milky way", "aurora", "auroras", "northern lights", "southern lights",
                 "night sky", "moon", "moonrise", "full moon", "eclipse", "comet", "meteor", "meteor shower", "galaxy",
                 "galaxies", "nebula", "constellation", "astronomy", "supermoon", "lunar"],
            notZh: ["月亮谷", "月球陨石坑"], notEn: ["lunar new year", "moon jellyfish"]), // l10n:keep
        .plants: Words(
            zh: ["花", "樱", "树", "林", "叶", "薰衣草", "郁金香", "枫", "竹", "稻田", "麦田", "仙人掌", "向日葵", "玫瑰", "莲", // l10n:keep
                 "荷花", "梅花", "菊", "兰花", "苔", "蘑菇", "草原", "草地", "红杉", "胡杨", "银杏", "葡萄园", "茶园"], // l10n:keep
            en: ["flower", "blossom", "bloom", "blooming", "cherry", "tree", "forest", "woods", "woodland", "leaves", "leaf",
                 "foliage", "tulip", "lavender", "garden", "meadow", "wildflower", "poppy", "poppies", "sunflower", "lotus",
                 "bamboo", "maple", "cactus", "cacti", "orchid", "rose", "moss", "fern", "mushroom", "fungi", "redwood",
                 "sequoia", "baobab", "vineyard", "tea plantation", "rice terraces", "autumn", "fall colors", "fall foliage",
                 "grove", "rainforest", "jungle"],
            notZh: ["花豹", "花栗鼠", "柏林", "林肯", "布鲁克林", "都柏林", "克里姆林", "格林", "兰克林", "树懒", "菊石"], // l10n:keep
            notEn: ["mid autumn"]),
        .animals: Words(
            zh: ["鸟", "熊", "狐", "鹿", "狼", "猫", "犬", "狗", "鲸", "海豚", "企鹅", "猴", "大象", "象群", "狮", "虎", "豹", "马", // l10n:keep
                 "鱼", "龟", "蝴蝶", "松鼠", "兔", "雀", "鹰", "鸭", "鹅", "鹤", "鸮", "海豹", "海狮", "水獭", "浣熊", "羊", "牛", // l10n:keep
                 "骆驼", "长颈鹿", "斑马", "河马", "犀牛", "袋鼠", "考拉", "熊猫", "蜂", "蛙", "蜥蜴", "鳄", "鹦鹉", "火烈鸟", // l10n:keep
                 "鹈鹕", "海鹦", "猩猩", "獾", "刺猬", "麋鹿", "驯鹿", "野牛", "水母", "章鱼", "蝙蝠", "鸽", "鸦", "鹭", "鹳", // l10n:keep
                 "鸥", "幼崽", "动物", "鲨", "海星", "貂", "狸", "羚", "鼠", "蜻蜓", "瓢虫", "萤火虫", "螃蟹", "海葵"], // l10n:keep
            en: ["bird", "bear", "fox", "foxes", "deer", "wolf", "wolves", "cat", "dog", "whale", "dolphin", "penguin", "monkey",
                 "elephant", "lion", "lioness", "tiger", "leopard", "cheetah", "horse", "fish", "turtle", "tortoise", "butterfly",
                 "butterflies", "squirrel", "rabbit", "hare", "owl", "eagle", "duck", "goose", "geese", "swan", "crane", "seal",
                 "sea lion", "otter", "raccoon", "sheep", "goat", "ibex", "cow", "cattle", "camel", "giraffe", "zebra", "hippo",
                 "hippopotamus", "rhino", "kangaroo", "koala", "panda", "bee", "frog", "lizard", "crocodile", "alligator",
                 "parrot", "flamingo", "pelican", "puffin", "orangutan", "gorilla", "chimpanzee", "badger", "hedgehog", "moose",
                 "elk", "reindeer", "caribou", "bison", "buffalo", "jellyfish", "octopus", "bat", "pigeon", "crow", "heron",
                 "stork", "gull", "seagull", "cub", "shark", "lemur", "sloth", "lynx", "bobcat", "jaguar", "marmot",
                 "dragonfly", "dragonflies", "ladybug", "firefly", "fireflies", "crab", "hummingbird", "kingfisher",
                 "woodpecker", "robin", "sparrow", "finch", "macaque", "walrus", "manatee", "salmon", "wildlife", "animal"],
            notZh: ["罗马", "马德里", "马来", "马尔代夫", "马赛", "马耳他", "马丘比丘", "马略卡", "马拉", "马其顿", "马萨", "马里", // l10n:keep
                    "马达加斯加", "马六甲", "马尼拉", "马蹄湾", "马特洪峰", "牛津", "鹿特丹", "熊本", "虎跳峡", "鱼尾狮", "鸟巢", // l10n:keep
                    "金鱼草", "羊角村", "海星", "鸟瞰", "鸟居", "鱼河", "鹿儿岛", "羊卓", "马德拉", "马纳", "马焦雷", "马尔", "马恩", "猴面包", "鹿谷"], // l10n:keep
            notEn: ["fox glacier", "robin hood", "cat ba"]),
        .city: Words(
            zh: ["城市", "市区", "市中心", "都市", "镇", "村", "街", "广场", "天际线", "夜景", "港口", "老城", "古城", "城区", "运河"], // l10n:keep
            en: ["city", "cities", "town", "village", "street", "square", "plaza", "skyline", "skyscraper", "downtown", "old town",
                 "harbor", "harbour", "port", "cityscape", "metropolis", "neighborhood", "quarter", "market", "alley", "canal",
                 "promenade"],
            notEn: ["harbor seal", "harbour seal"]),
        .architecture: Words(
            zh: ["桥", "塔", "寺", "教堂", "宫", "堡", "庙", "楼", "灯塔", "修道院", "博物馆", "遗址", "神殿", "剧院", "车站", // l10n:keep
                 "大厦", "建筑", "清真寺", "长城", "古迹", "庄园", "别墅", "城墙", "宝塔", "神社", "风车", "大坝", "图书馆", // l10n:keep
                 "凯旋门", "陵", "殿", "亭", "阁", "牌坊"], // l10n:keep
            en: ["bridge", "tower", "temple", "church", "cathedral", "palace", "castle", "abbey", "monastery", "lighthouse",
                 "museum", "ruins", "mosque", "fortress", "fort", "chapel", "basilica", "theater", "theatre", "station",
                 "building", "pagoda", "shrine", "library", "stadium", "windmill", "dam", "monument", "memorial", "mausoleum",
                 "tomb", "triumphal arch", "arc de triomphe", "aqueduct", "amphitheater", "colosseum", "pyramid", "great wall",
                 "manor", "villa", "mansion", "gate", "dome", "observatory", "opera house", "skyscraper", "architecture",
                 "citadel", "minaret"],
            // 天然的拱、塔、桥和以建筑命名的地貌不算；“塔”常出现在音译的地名里
            notZh: ["塔斯马尼亚", "塔希提", "塔克拉玛干", "塔里木", "塔霍", "魔鬼塔", "塔兰", "玛塔", "马塔", "卡塔", "斯塔", // l10n:keep
                    "圣塔", "塔纳", "塔特拉", "塔吉", "塔拉", "宫灯", "丘陵", "宫崎", "堡礁", "教堂湾", "天然桥"], // l10n:keep
            notEn: ["half dome", "cathedral valley", "space station", "devils tower", "monument valley", "national monument",
                    "cathedral cove", "cathedral rock", "natural bridge", "gates of the arctic", "pyramid lake"]),
        .landscape: Words(
            zh: ["风光", "风景", "景观", "国家公园", "公园", "沙漠", "沙丘", "草原", "田野", "日落", "日出", "云海", "峡谷", "山谷", // l10n:keep
                 "荒野", "高地", "田园"], // l10n:keep
            en: ["landscape", "national park", "state park", "provincial park", "nature reserve", "national forest",
                 "national monument", "monument valley", "desert", "dune", "valley", "countryside", "field", "sunset", "sunrise",
                 "highlands", "prairie", "savanna", "savannah", "plains", "badlands", "steppe", "tundra", "wilderness",
                 "scenery", "hill", "hills"],
            notZh: ["沙丘鹤"]), // l10n:keep
    ]

    /// 标题（可以同时给中文和英文的标题、说明）里出现的分类，按 WallpaperTopic 的顺序
    public static func topics(titles: [String]) -> [WallpaperTopic] {
        let text = titles.joined(separator: " ")
        let words = englishWords(text)
        var hit = Set<WallpaperTopic>()
        for (topic, w) in table where matches(text, words, w) { hit.insert(topic) }
        // 山峰、水景、冰雪也算风光
        if !hit.isDisjoint(with: [.mountains, .water, .snow]) { hit.insert(.landscape) }
        return WallpaperTopic.allCases.filter { hit.contains($0) }
    }

    static func matches(_ text: String, _ words: [String], _ w: Words) -> Bool {
        var zh = text
        for x in w.notZh { zh = zh.replacingOccurrences(of: x, with: " ") }
        if w.zh.contains(where: { zh.contains($0) }) { return true }
        var joined = " " + words.joined(separator: " ") + " "
        var words = words
        if !w.notEn.isEmpty {
            // 换成两个空格，前后的词还是分开的
            for x in w.notEn { joined = joined.replacingOccurrences(of: " \(x) ", with: "  ").replacingOccurrences(of: " \(x)s ", with: "  ") }
            words = joined.split(separator: " ").map(String.init)
        }
        for kw in w.en {
            if kw.contains(" ") {
                if joined.contains(" \(kw) ") || joined.contains(" \(kw)s ") { return true }
            } else if words.contains(where: { $0 == kw || $0 == kw + "s" || $0 == kw + "es" }) {
                return true
            }
        }
        return false
    }

    /// 小写的英文单词（字母以外的都当分隔）
    static func englishWords(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter && $0.isASCII) }.map(String.init)
    }
}
