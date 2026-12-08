import CoreShell
import Foundation

/// 精选书城、男/女频榜单、分类、主题书单、热搜词、书评、社区帖子与默认书源种子数据
public enum ZSCatalogSeedService {
    public static let hotSearchWords: [String] = [
        "夜的命名术", "诡秘之主", "深空彼岸", "大奉打更人", "凡人修仙传", "雪中悍刀行", "剑来", "道诡异仙", "凤囚凰", "知否知否"
    ]

    public static let maleCategories: [(name: String, countText: String)] = [
        ("玄幻奇幻", "12.4 万本"),
        ("都市异能", "9.8 万本"),
        ("仙侠探案", "6.2 万本"),
        ("古典仙侠", "5.4 万本"),
        ("科幻未来", "4.7 万本"),
        ("历史军事", "3.5 万本")
    ]

    public static let femaleCategories: [(name: String, countText: String)] = [
        ("古代言情", "8.6 万本"),
        ("现代言情", "7.9 万本"),
        ("幻想言情", "4.3 万本"),
        ("悬疑推理", "2.9 万本")
    ]

    public static func defaultBooks() -> [ZSBook] {
        [
            ZSBook(
                id: "book-ymms",
                title: "夜的命名术",
                author: "会说话的肘子",
                category: "都市异能",
                gender: .male,
                summary: "蓝与紫的霓虹中，浓密的钢铁苍穹下，数据洪流的前端，是科技革命之后的世界，也是现实与虚幻的分界。",
                coverHexColor: "#1D3557",
                wordCountText: "365万字",
                ratingScore: 9.4,
                followerCount: 286000,
                isCompleted: true,
                latestChapterTitle: "第5章 永夜降临前的钟声",
                chapters: makeSampleChapters(
                    bookID: "book-ymms",
                    bookTitle: "夜的命名术",
                    titles: ["第1章 倒计时归零", "第2章 里世界的门扉", "第3章 钢铁苍穹下的霓虹", "第4章 禁忌物002", "第5章 永夜降临前的钟声"]
                )
            ),
            ZSBook(
                id: "book-gmzz",
                title: "诡秘之主",
                author: "爱潜水的乌贼",
                category: "玄幻奇幻",
                gender: .male,
                summary: "蒸汽与机械的浪潮中，谁能触及非凡？历史和黑暗的迷雾里，又是谁在耳语？我从诡秘中醒来，睁眼看见这个世界。",
                coverHexColor: "#4A154B",
                wordCountText: "446万字",
                ratingScore: 9.7,
                followerCount: 512000,
                isCompleted: true,
                latestChapterTitle: "第5章 灰雾之上的塔罗会",
                chapters: makeSampleChapters(
                    bookID: "book-gmzz",
                    bookTitle: "诡秘之主",
                    titles: ["第1章 绯红", "第2章 廷根市的煤气灯", "第3章 占卜家途径", "第4章 值夜者小队", "第5章 灰雾之上的塔罗会"]
                )
            ),
            ZSBook(
                id: "book-dfdg",
                title: "大奉打更人",
                author: "卖报小郎君",
                category: "仙侠探案",
                gender: .male,
                summary: "这个世界，有儒；有道；有佛；有妖；有术士。警校毕业的许七安幽幽醒来，发现自己身处牢狱之中。",
                coverHexColor: "#A70B0B",
                wordCountText: "380万字",
                ratingScore: 9.3,
                followerCount: 345000,
                isCompleted: true,
                latestChapterTitle: "第4章 司天监炼金术",
                chapters: makeSampleChapters(
                    bookID: "book-dfdg",
                    bookTitle: "大奉打更人",
                    titles: ["第1章 牢狱惊醒", "第2章 打更人衙门", "第3章 税银失窃案", "第4章 司天监炼金术"]
                )
            ),
            ZSBook(
                id: "book-jl",
                title: "剑来",
                author: "烽火戏诸侯",
                category: "古典仙侠",
                gender: .male,
                summary: "大千世界，无奇不有。我陈平安，唯有一剑，可搬山，倒海，降妖，镇魔，敕神，摘星，断江，摧城，开天！",
                coverHexColor: "#2D6A4F",
                wordCountText: "1120万字",
                ratingScore: 9.5,
                followerCount: 410000,
                isCompleted: false,
                latestChapterTitle: "第4章 剑气长城",
                chapters: makeSampleChapters(
                    bookID: "book-jl",
                    bookTitle: "剑来",
                    titles: ["第1章 惊蛰", "第2章 骊珠洞天", "第3章 泥瓶巷少年", "第4章 剑气长城"]
                )
            ),
            ZSBook(
                id: "book-zfzf",
                title: "知否知否应是绿肥红瘦",
                author: "关心则乱",
                category: "古代言情",
                gender: .female,
                summary: "一个消极怠工的古代庶女，生活如此艰难，何必还要争强好胜？偏偏命运将她推向波澜壮阔的宅门风云。",
                coverHexColor: "#9B2226",
                wordCountText: "160万字",
                ratingScore: 9.6,
                followerCount: 238000,
                isCompleted: true,
                latestChapterTitle: "第3章 暮苍斋夜话",
                chapters: makeSampleChapters(
                    bookID: "book-zfzf",
                    bookTitle: "知否知否应是绿肥红瘦",
                    titles: ["第1章 盛家六姑娘", "第2章 寿安堂学规矩", "第3章 暮苍斋夜话"]
                )
            ),
            ZSBook(
                id: "book-fqh",
                title: "凤囚凰",
                author: "天衣有风",
                category: "古代言情",
                gender: .female,
                summary: "那一袭白衣胜雪，一见容止误终身。南北朝风云激荡，权谋与深情交织的传世佳作。",
                coverHexColor: "#6D597A",
                wordCountText: "118万字",
                ratingScore: 9.1,
                followerCount: 194000,
                isCompleted: true,
                latestChapterTitle: "第3章 公主府棋局",
                chapters: makeSampleChapters(
                    bookID: "book-fqh",
                    bookTitle: "凤囚凰",
                    titles: ["第1章 山阴公主", "第2章 竹林初见", "第3章 公主府棋局"]
                )
            )
        ]
    }

    public static func bookByID(_ id: String) -> ZSBook? {
        defaultBooks().first { $0.id == id }
    }

    public static func rankings() -> [ZSRankingCategory] {
        [
            ZSRankingCategory(id: "rank-male-hot", title: "追书最热榜 Top100", subtitle: "全站读者实时在读热度飙升", gender: .male, bookIDs: ["book-gmzz", "book-ymms", "book-dfdg", "book-jl"]),
            ZSRankingCategory(id: "rank-male-score", title: "好评口碑神作榜", subtitle: "9.3分以上高口碑完结与连载", gender: .male, bookIDs: ["book-gmzz", "book-jl", "book-ymms", "book-dfdg"]),
            ZSRankingCategory(id: "rank-male-end", title: "完结精品榜", subtitle: "一口气看到底不等待", gender: .male, bookIDs: ["book-gmzz", "book-ymms", "book-dfdg"]),
            ZSRankingCategory(id: "rank-female-hot", title: "女生最热榜", subtitle: "古言现言高人气精选", gender: .female, bookIDs: ["book-zfzf", "book-fqh"]),
            ZSRankingCategory(id: "rank-female-score", title: "女生高分经典榜", subtitle: "书虫反复重刷的口碑佳作", gender: .female, bookIDs: ["book-zfzf", "book-fqh"])
        ]
    }

    public static func themeTopics() -> [ZSThemeTopic] {
        [
            ZSThemeTopic(
                id: "topic-1",
                title: "【十年老书虫珍藏】世界观宏大、逻辑在线的必看神作",
                curator: "青衫客",
                description: "拒绝无脑爽文！这份书单精选近年来设定最严谨、文笔最稳的几部现象级作品，适合长假沉浸式阅读。",
                collectorCount: 18420,
                tag: "本周最热",
                bookIDs: ["book-gmzz", "book-ymms", "book-jl"]
            ),
            ZSThemeTopic(
                id: "topic-2",
                title: "熬夜停不下来！悬疑探案 + 权谋智斗高能合集",
                curator: "打更人分部",
                description: "环环相扣的案件推理与朝堂暗涌，每一章结尾都让人忍不住点下一章。",
                collectorCount: 11290,
                tag: "最新发布",
                bookIDs: ["book-dfdg", "book-zfzf", "book-fqh"]
            )
        ]
    }

    public static func defaultReviews() -> [ZSBookReview] {
        [
            ZSBookReview(bookID: "book-gmzz", author: "塔罗会成员", rating: 5, content: "克苏鲁+维多利亚蒸汽朋克的天花板，伏笔回收极其震撼！", likeCount: 842),
            ZSBookReview(bookID: "book-ymms", author: "表世界旅人", rating: 5, content: "庆尘和李叔同的师徒线写得太棒了，节奏明快不拖沓。", likeCount: 519),
            ZSBookReview(bookID: "book-dfdg", author: "司天监学徒", rating: 4, content: "前中期探案极度精彩，幽默与热血兼备。", likeCount: 312)
        ]
    }

    public static func defaultBookSources() -> [ZSBookSourceRule] {
        [
            ZSBookSourceRule(
                id: "source-boquge",
                name: "笔趣阁 (boquge)",
                host: "https://www.boquge.com/",
                searchUrl: "https://www.boquge.com/search.htm?keyword=%@",
                searchEncoding: .gbk,
                booksSelector: ".panel-body ul li",
                bookNameRule: "@.col-xs-3 a@0@",
                bookAuthorRule: "@.col-xs-2@0@",
                bookUrlRule: "@.col-xs-3 a@0@abs:href",
                bookLastChapterRule: "@.col-xs-4 a@0@",
                chaptersSelector: ".list-group-item li a",
                contentRule: "@div#txtContent@0@",
                contentReplace: "",
                contentRemove: "笔趣阁手机版阅读网址"
            ),
            ZSBookSourceRule(
                id: "source-yetianlian",
                name: "夜天恋书源 (UTF-8)",
                host: "https://www.yetianlian.com/",
                searchUrl: "https://www.yetianlian.com/s.php?ie=utf-8&q=%@",
                searchEncoding: .utf8,
                booksSelector: ".bookbox",
                bookNameRule: "@.bookname a@0@",
                bookAuthorRule: "@.author@0@",
                bookUrlRule: "@.bookname a@0@abs:href",
                bookLastChapterRule: "@.update a@0@",
                chaptersSelector: ".listmain dl dd a",
                contentRule: "@div#content@0@"
            ),
            ZSBookSourceRule(
                id: "source-qidian-mirror",
                name: "追书官方精选源",
                host: "https://api.zhuishushenqi.com/",
                searchUrl: "https://api.zhuishushenqi.com/book/fuzzy-search?query=%@",
                searchEncoding: .utf8,
                booksSelector: ".book-item",
                bookNameRule: "@.title@0@",
                bookAuthorRule: "@.author@0@",
                bookUrlRule: "@a@0@abs:href",
                bookLastChapterRule: "@.latest@0@",
                chaptersSelector: ".chapter-list a",
                contentRule: "@div#chapterContent@0@"
            )
        ]
    }

    public static func defaultCommunityPosts() -> [ZSCommunityPost] {
        [
            ZSCommunityPost(
                id: "post-1",
                author: "书荒拯救者",
                title: "【推书】最近熬夜追完的 3 本高质量完结神作",
                body: "强推《诡秘之主》与《夜的命名术》，世界观极其扎实，适合开启仿真翻页配合羊皮纸护眼模式慢慢读。",
                channel: .review,
                tag: "精选书评",
                likeCount: 328,
                comments: [
                    ZSPostComment(author: "老书虫007", content: "诡秘确实封神，建议配上下滚动或者仿真翻页一口气看完！"),
                    ZSPostComment(author: "夜读党", content: "已加入书架，谢谢推荐！")
                ]
            ),
            ZSCommunityPost(
                id: "post-2",
                author: "规则达人",
                title: "自定义书源规则编写避坑指南（含 GBK 编码说明）",
                body: "在「我的 -> 书源管理 -> 新增/编辑书源」中可以填写规则并点击「规则验证」逐条核对 bookName / content，确认全部绿色通过后再保存。",
                channel: .discussion,
                tag: "书源教程",
                likeCount: 215,
                comments: [
                    ZSPostComment(author: "iOS开发者", content: "GBK 自动探测终于不乱码了，赞！")
                ]
            ),
            ZSCommunityPost(
                id: "post-3",
                author: "书荒求助君",
                title: "求推几本类似《大奉打更人》的轻松探案仙侠文",
                body: "刚看完大奉有点书荒，求各位大佬推荐文笔好、不降智、带点悬疑推理元素的仙侠或古言！",
                channel: .bookAid,
                tag: "书荒互助",
                likeCount: 96,
                comments: [
                    ZSPostComment(author: "青衫客", content: "可以试试《剑来》或者女频的《知否知否》，布局都很细腻。")
                ]
            ),
            ZSCommunityPost(
                id: "post-4",
                author: "夜读听书党",
                title: "睡前听书 + 自动翻页模式太香了",
                body: "把电脑里的 TXT 小说传进沙盒，点击书架右上角「导入TXT」即可自动识别 UTF-8 / GBK 编码并切分章节，配合听书语速调节超舒服。",
                channel: .following,
                tag: "关注动态",
                likeCount: 149,
                comments: []
            )
        ]
    }

    public static func defaultNotifications() -> [ZSNotificationItem] {
        [
            ZSNotificationItem(id: "noti-1", title: "书架更新提醒", detail: "你收藏的《剑来》已更新最新章节「第4章 剑气长城」", isImportant: true),
            ZSNotificationItem(id: "noti-2", title: "签到奖励到账", detail: "连续签到奖励 +20 追书金币已发放至个人账户", isImportant: true),
            ZSNotificationItem(id: "noti-3", title: "社区互动提醒", detail: "「老书虫007」回复了你的推书帖子", isImportant: false)
        ]
    }

    /// 有声听书专区预置专辑（支持离线语音朗读、倍速、定时关闭与播放列表）
    public static func defaultAudioAlbums() -> [ZSAudioAlbum] {
        [
            ZSAudioAlbum(
                id: "audio-gmzz",
                title: "诡秘之主 · 多人精品有声剧",
                narrator: "头陀渊 / 塔罗剧社",
                category: "玄幻奇幻",
                playCountText: "2.6亿播放",
                coverHexColor: "2C3E50",
                intro: "蒸汽与机械的浪潮中，谁能触及非凡？精选原著高燃名场面，沉浸式多角色演播。",
                tracks: [
                    ZSAudioTrack(id: "a-gm-1", index: 0, title: "第1集 绯红之月", durationText: "14:20", scriptText: "痛，好痛。头好痛。光怪陆离满是低语的梦境迅速支离破碎，熟睡中的周明瑞只觉得脑袋抽痛异常，仿佛被人用棒子狠狠抡了一下。迷迷糊糊间，他睁开眼睛，看到了窗外高悬的绯红之月。"),
                    ZSAudioTrack(id: "a-gm-2", index: 1, title: "第2集 灰雾之上", durationText: "16:05", scriptText: "福生玄黄天尊，福生玄黄仙君。顺时针走完四步之后，周明瑞耳边响起了疯狂的呓语。紧接着，无边无际的灰雾涌现，一座巍峨古老的宫殿矗立在苍穹之上。"),
                    ZSAudioTrack(id: "a-gm-3", index: 2, title: "第3集 塔罗会初立", durationText: "15:48", scriptText: "青铜长桌最上首，愚者先生靠在高背椅上，温和而平静地说道：我们可以定期在这里举行聚会，交换各自的情报与非凡材料。")
                ]
            ),
            ZSAudioAlbum(
                id: "audio-dfdg",
                title: "大奉打更人 · 爆笑探案有声书",
                narrator: "有声的紫襟",
                category: "仙侠悬疑",
                playCountText: "1.9亿播放",
                coverHexColor: "7F2626",
                intro: "许七安从税银案起步，抽丝剥茧破奇案，诗词镇朝堂，热血与幽默齐飞。",
                tracks: [
                    ZSAudioTrack(id: "a-df-1", index: 0, title: "第1集 牢狱开局", durationText: "13:10", scriptText: "大奉京兆府大牢内，许七安醒来时只觉得一股霉味扑面而来。得知二叔押运的税银不翼而飞，全家即将流放边疆，他迅速冷静下来，开始排查税银失窃的真相。"),
                    ZSAudioTrack(id: "a-df-2", index: 1, title: "第2集 假银真相", durationText: "15:30", scriptText: "水中沉银，火炼成灰，这哪里是官银，分明是用金属钠与假料调包的把戏！许七安一语道破天机，令满堂捕快震惊不已。")
                ]
            ),
            ZSAudioAlbum(
                id: "audio-ymms",
                title: "夜的命名术 · 赛博悬疑剧场",
                narrator: "晨诵无声",
                category: "都市科幻",
                playCountText: "9800万播放",
                coverHexColor: "1F4E5F",
                intro: "表世界与里世界双线穿梭，当倒计时归零，命运的齿轮开始转动。",
                tracks: [
                    ZSAudioTrack(id: "a-ym-1", index: 0, title: "第1集 倒计时归零", durationText: "12:45", scriptText: "蓝与紫的霓虹中，浓密的钢铁苍穹下，庆尘低头看着手腕上不断跳动的数字。三、二、一，归零的瞬间，整个教室仿佛静止了下来。"),
                    ZSAudioTrack(id: "a-ym-2", index: 1, title: "第2集 十八号监狱", durationText: "14:50", scriptText: "冰冷的铁栅栏后，一位神色从容的中年人坐在木椅上，微笑着看向刚来到里世界的少年：年轻人，你想学骑士的呼吸法吗？")
                ]
            ),
            ZSAudioAlbum(
                id: "audio-zfzf",
                title: "知否知否 · 古言宅斗精讲",
                narrator: "云天河 / 桑梓",
                category: "古言历史",
                playCountText: "1.1亿播放",
                coverHexColor: "6C4A7A",
                intro: "盛明兰步步为营的智慧人生，细腻还原宋代世家风貌。",
                tracks: [
                    ZSAudioTrack(id: "a-zf-1", index: 0, title: "第1集 盛家六姑娘", durationText: "14:00", scriptText: "江南烟雨蒙蒙，盛府后院的青石小径上，年幼的明兰收起锋芒，安安静静地陪在祖母身旁学习管家与处世之道。")
                ]
            )
        ]
    }

    private static func makeSampleChapters(bookID: String, bookTitle: String, titles: [String]) -> [ZSChapter] {
        titles.enumerated().map { idx, title in
            let paragraphs = (1...14).map { pIdx in
                "　　《\(bookTitle)》\(title) · 第\(pIdx)段。窗外细雨微凉，街角路灯在湿润的青石板上拉出长长的光影。少年合上手中泛黄的旧笔记，抬头望向远处起伏的楼宇轮廓，心中默默推演着接下来的每一步棋局。翻过这一页，新的篇章已在风声中悄然展开。"
            }.joined(separator: "\n\n")
            return ZSChapter(
                id: "\(bookID)-ch-\(idx)",
                index: idx,
                title: title,
                content: paragraphs
            )
        }
    }
}
