/// Structured Chinese guide (short card tag + rich detail breakdown) for all
/// curated built-in Cloud NP3 (182) and Film LUT (214) presets.
class PresetGuideInfo {
  const PresetGuideInfo({
    required this.shortTag,
    required this.summary,
    required this.toneStyle,
    required this.lightTip,
    required this.scenes,
  });

  final String shortTag; // 4-6 Chinese chars displayed right under grid card title
  final String summary; // 1-line rich summary shown in the detail banner
  final String toneStyle; // Color & contrast characteristics
  final String lightTip; // Recommended lighting & exposure
  final List<String> scenes; // Recommended shooting subjects
}

class PresetGuide {
  static final Map<String, PresetGuideInfo> _cache = {};

  static PresetGuideInfo describe({
    required String id,
    required String title,
    String? subtitle,
    required String category,
    required bool isCloud,
  }) {
    final key = '$id|$title|$category|$isCloud';
    return _cache.putIfAbsent(
      key,
      () => _resolve(title: title, subtitle: subtitle ?? '', category: category, isCloud: isCloud),
    );
  }

  static PresetGuideInfo _resolve({
    required String title,
    required String subtitle,
    required String category,
    required bool isCloud,
  }) {
    final t = '$title $subtitle'.toLowerCase();

    // 0. HaloLab Curated Modern Portrait LUTs (10 bespoke direct-out portrait recipes)
    if (t.contains('clear jp portrait')) {
      return const PresetGuideInfo(
        shortTag: '日系清透人像',
        summary: '干净通透的日系空气感直出，去黄提亮肤色、暗部带极微青蓝空气感，日常约拍闭眼用',
        toneStyle: '柔和低反差、肤色清淡去蜡黄，草木偏柔和青绿，纯黑保持中性干净不发紫',
        lightTip: '晴天散射光、阴天户外或窗边顺光最佳，建议 +0.3~0.7 EV 曝光更通透',
        scenes: ['日系写真', '校园约拍', '窗边人像', '日常清新'],
      );
    }
    if (t.contains('creamy skin portrait')) {
      return const PresetGuideInfo(
        shortTag: '奶油美肌人像',
        summary: '温柔低对比暖粉奶油肌，柔滑高光滚降自带柔和滤镜，婚纱、情侣与温柔写真神器',
        toneStyle: '高光奶油柔滑、肤色暖粉细腻不假白，暗部微抬柔雾感且中性无偏色',
        lightTip: '逆光、室内柔光、浅色系穿搭最出片，配合轻微白柔滤镜质感翻倍',
        scenes: ['奶油约拍', '情侣婚纱', '逆光温柔', '甜品探店'],
      );
    }
    if (t.contains('korean cold white')) {
      return const PresetGuideInfo(
        shortTag: '韩系冷白皮',
        summary: '精准去黄提亮肤色明度，通透粉白冷调不惨白，室内补光与阴天人像一秒变清透',
        toneStyle: '冷白高调、肤色明度提升且去黄偏粉，画面干干净净，高光细腻柔和',
        lightTip: '阴天、室内白色背景或柔和补光下极佳，注意避免大晴天硬光直射',
        scenes: ['韩系写真', '室内美颜', '清纯人像', '浅色穿搭'],
      );
    }
    if (t.contains('window light soft')) {
      return const PresetGuideInfo(
        shortTag: '窗光柔美人像',
        summary: '忠实自然的高质感人像色调，细腻保护皮肤过渡与暗部层次，最耐看的全能挂机人像',
        toneStyle: '自然微暖、肤色还原真实耐看，不过度调色，光影过渡平滑高级',
        lightTip: '室内窗光、咖啡馆、柔和日光全天候通吃，正常曝光即可直出大片',
        scenes: ['窗光人像', '日常约拍', '生活纪实', '全能挂机'],
      );
    }
    if (t.contains('golden sunset portrait')) {
      return const PresetGuideInfo(
        shortTag: '落日逆光人像',
        summary: '高光染上通透琥珀暖金、肤色红润健康不发焦，黄昏逆光发丝氛围感直接拉满',
        toneStyle: '琥珀暖金高光配扎实自然暗部，绿叶微偏秋日暖调，肤色立体红润',
        lightTip: '日落前一小时逆光/侧逆光最佳，测光以人脸为准适当减 -0.3 EV 保夕阳高光',
        scenes: ['落日逆光', '海边黄昏', '草坪夕阳', '情绪氛围'],
      );
    }
    if (t.contains('peach soda portrait')) {
      return const PresetGuideInfo(
        shortTag: '元气蜜桃少女',
        summary: '轻甜粉橘调叠加明亮通透反差，自带夏日汽水般活泼少女感，甜美风格直出首选',
        toneStyle: '明快粉橘高光、红润元气肤色，饱和度活泼清爽且暗部干净不脏',
        lightTip: '明亮晴天、花海、游乐园或浅色糖果系穿搭极出片，可 +0.3 EV',
        scenes: ['甜美少女', '春日花海', '夏日出游', '元气街拍'],
      );
    }
    if (t.contains('editorial studio')) {
      return const PresetGuideInfo(
        shortTag: '杂志棚拍高级灰',
        summary: '克制高级的微低饱和立体光影，压低背景杂色突出人物肤色质感，棚拍与穿搭高级感拉满',
        toneStyle: '立体扎实对比、背景冷灰克制，同时精准保留人物肤色温润质感',
        lightTip: '强侧光、棚拍单灯、建筑阴影或极简纯色墙面前效果极具时尚杂志感',
        scenes: ['时尚穿搭', '棚拍人像', '情绪特写', '建筑人像'],
      );
    }
    if (t.contains('hk vintage portrait')) {
      return const PresetGuideInfo(
        shortTag: '港风复古人像',
        summary: '经典暖黄高光搭配克制青绿暗部，专为人物优化不脏脸，老街霓虹与复古情绪人像绝配',
        toneStyle: '暖金高光 + 复古胶片微青阴影，肤色精准保真不泛绿，纯黑干净无紫边',
        lightTip: '老街骑楼、走廊暖灯、霓虹夜景或复古穿搭，配合轻微黑柔更像港片剧照',
        scenes: ['港风街拍', '复古人像', '霓虹老街', '胶片情绪'],
      );
    }
    if (t.contains('forest oxygen portrait')) {
      return const PresetGuideInfo(
        shortTag: '森系氧气人像',
        summary: '把杂乱草木统一为清新通透浅青绿，同时独立保护人物红润白皙肤色绝不泛绿',
        toneStyle: '清新氧气青绿背景 + 红润干净肤色分离处理，画面清爽透气有森林感',
        lightTip: '公园草坪、森林树荫、林间逆光斑驳光影下最惊艳，建议 +0.3 EV',
        scenes: ['森系人像', '公园草坪', '夏日树荫', '户外写真'],
      );
    }
    if (t.contains('night flash portrait')) {
      return const PresetGuideInfo(
        shortTag: '夜景直闪人像',
        summary: '强力柔化高光肩部防闪光灯脸部惨白过曝，保留浓郁复古暗调氛围，夜晚直闪人像利器',
        toneStyle: '强高光滚降压制油光过曝，浓郁暖调肤色配深邃复古暗部，极具胶片闪灯味',
        lightTip: '夜晚街道机顶直闪、酒吧/便利店暖光或高反差室内夜景直接开拍',
        scenes: ['夜景直闪', '派对聚会', '胶片夜拍', '复古街拍'],
      );
    }

    // 1. Exact / signature film stock & creator recipe encyclopedia (highest precision)
    if (t.contains('portra 800') || t.contains('portra800')) {
      return const PresetGuideInfo(
        shortTag: '高感暖调人像',
        summary: '柯达经典高感负片，肤色红润通透、暗部微暖有质感，室内微光与逆光人像极稳',
        toneStyle: '高光奶油柔滑，肤色偏暖杏红，暗部保留细腻灰阶与自然电影颗粒感',
        lightTip: '黄昏、室内窗光、咖啡馆暖灯或微光街景，可适当 +0.3 EV 让肤色更通透',
        scenes: ['微光人像', '咖啡馆探店', '黄昏街拍', '室内纪实'],
      );
    }
    if (t.contains('portra 400') || t.contains('portra400')) {
      return const PresetGuideInfo(
        shortTag: '万能人像胶片',
        summary: '公认全能胶片王，肤色自然耐看、高光宽容度高，人像风景闭眼直出都不容易翻车',
        toneStyle: '暖中性均衡发色，中灰干净柔和，高光平滑过渡不惨白，自带温和胶片感',
        lightTip: '全天候通用，晴天顺光/侧逆光与柔和阴天表现俱佳，建议正常或 +0.3 EV 曝光',
        scenes: ['日常人像', '旅拍记录', '婚纱约拍', '全能挂机'],
      );
    }
    if (t.contains('portra 160') || t.contains('portra160') || t.contains('portra')) {
      return const PresetGuideInfo(
        shortTag: '细腻柔美肤色',
        summary: '细腻低反差暖调人像负片，肤质柔和清淡，适合高质感棚拍与日光清新写真',
        toneStyle: '低反差高宽容度，肤色干净通透不偏黄，浅绿与淡蓝过渡自然优雅',
        lightTip: '明亮日光或柔和散射光最佳，配合过曝 +0.3~0.7 EV 更有空气奶油感',
        scenes: ['日光写真', '清新婚礼', '浅色穿搭', '窗光人像'],
      );
    }
    if (t.contains('gold 200') || t.contains('gold200') || t.contains('kgold')) {
      return const PresetGuideInfo(
        shortTag: '晴日暖金胶片',
        summary: '柯达标志性金黄暖调，自带阳光滤镜和怀旧夏日气息，晴天直出氛围感拉满',
        toneStyle: '高光与中灰偏暖金黄，红色与琥珀色浓郁有活力，暗部略带复古暖棕',
        lightTip: '晴朗午后、落日余晖、海边与老街砖墙效果最惊艳，阴天慎用以免偏黄',
        scenes: ['晴天出游', '夏日海边', '复古街拍', '秋日暖阳'],
      );
    }
    if (t.contains('ektar')) {
      return const PresetGuideInfo(
        shortTag: '鲜艳锐利风光',
        summary: '高饱和高反差专业负片，红蓝色彩浓郁通透，适合风光、建筑与色彩鲜明的旅拍',
        toneStyle: '饱和度饱满、对比扎实，蓝天更深邃、红橙更明艳，画面通透利落',
        lightTip: '晴天顺光或大光比风景极出片；拍人像建议把浓度回调至 60%~70% 避免肤色偏红',
        scenes: ['自然风光', '海岛蓝天', '色彩建筑', '晚霞花海'],
      );
    }
    if (t.contains('kodachrome')) {
      return const PresetGuideInfo(
        shortTag: '传奇浓郁正片',
        summary: '传奇纪实幻灯片风格，厚重扎实的暗部与标志性复古红蓝，故事感极强',
        toneStyle: '暗部深沉、反差有力，暖红与钢青对比经典，极具上世纪国家地理纪实味道',
        lightTip: '晴天侧光或强明暗光影最出层次，注意保护高光避免过曝',
        scenes: ['人文纪实', '城市街头', '老建筑', '复古旅拍'],
      );
    }
    if (t.contains('ektachrome')) {
      return const PresetGuideInfo(
        shortTag: '清冷复古正片',
        summary: '偏冷青蓝调的经典反转片，高光清脆通透、阴影微冷，充满复古时尚与冷调文艺感',
        toneStyle: '冷白高光配青蓝阴影，饱和度克制且反差利落，蓝绿与洋红质感独特',
        lightTip: '阴天、海边、雨后城市或现代极简建筑下格外耐看',
        scenes: ['冷调文艺', '现代建筑', '海边阴天', '时尚穿搭'],
      );
    }
    if (t.contains('ultramax') || t.contains('colorplus')) {
      return const PresetGuideInfo(
        shortTag: '烟火日常胶卷',
        summary: '浓郁生活气息的消费级胶卷色，暖黄带微绿的复古生活感，随手记录最有温度',
        toneStyle: '高光偏暖黄、暗部带一丝柔和复古绿，色彩明快但不失真实烟火气',
        lightTip: '日常晴天、夜市、街头便利店或室内闪灯直拍都很出片',
        scenes: ['生活碎片', '市井烟火', '朋友聚会', '随手扫街'],
      );
    }
    if (t.contains('500t') || t.contains('cinestill 800') || t.contains('800t')) {
      return const PresetGuideInfo(
        shortTag: '冷青夜景电影',
        summary: '钨丝灯电影卷传奇配色，冷青暗部碰撞暖橘灯光，夜晚街道与车流直接拍出电影剧照',
        toneStyle: '色温偏冷青，高光路灯与霓虹呈温暖橘红，对比立体且暗部层次通透',
        lightTip: '夜晚街灯、便利店、霓虹招牌、雨夜反光最佳，可配合黑柔与光晕效果翻倍',
        scenes: ['城市夜景', '霓虹街拍', '雨夜情绪', '夜间人像'],
      );
    }
    if (t.contains('250d') || t.contains('2383')) {
      return const PresetGuideInfo(
        shortTag: '影院胶片电影',
        summary: '柯达 2383 影院印片曲线，扎实青绿阴影配温暖皮肤高光，大银幕电影质感拉满',
        toneStyle: '经典青橙影院分离，暗部沉稳克制、肤色立体自然，高光呈柔润胶片滚降',
        lightTip: '白天侧光、强光影走廊或日落前后最佳，建议搭配 2.35:1 宽画幅更有剧照感',
        scenes: ['电影剧照', '城市光影', '情绪人像', '旅拍叙事'],
      );
    }
    if (t.contains('velvia')) {
      return const PresetGuideInfo(
        shortTag: '浓烈山海风光',
        summary: '富士风景神卷，翠绿与深蓝饱和浓郁、反差饱满，专攻雪山湖泊与日出日落大风光',
        toneStyle: '高饱和高反差反转片曲线，植物翠绿通透、天空深邃、落日洋红层次极强',
        lightTip: '日出日落、晴空云海与自然山水首选；拍人像时可降浓度至 50% 以保肤色自然',
        scenes: ['雪山湖泊', '森林草原', '日出晚霞', '大风光'],
      );
    }
    if (t.contains('provia')) {
      return const PresetGuideInfo(
        shortTag: '忠实通透正片',
        summary: '富士标准反转片，发色忠实清澈、蓝绿通透克制，是兼顾风景与日常的耐看挂机色',
        toneStyle: '中正通透的正片色彩，对比适中偏扎实，蓝天与肤色都干净自然不夸张',
        lightTip: '晴天、多云与室内自然光均表现稳定，极少偏色',
        scenes: ['旅行打卡', '城市漫步', '日常风景', '标准直出'],
      );
    }
    if (t.contains('pro 400h') || t.contains('400h')) {
      return const PresetGuideInfo(
        shortTag: '日系清透青绿',
        summary: '无数人像摄影师挚爱的日系胶卷，清新淡青绿与柔白肤色，逆光拍人极具空气感',
        toneStyle: '低反差清透冷暖平衡，绿色偏清雅薄荷青，高光洁净奶油感十足',
        lightTip: '晴天逆光、海边、草地与日系校园最出彩，建议 +0.3~0.7 EV 微微提亮',
        scenes: ['日系人像', '海边写真', '草坪森系', '小清新'],
      );
    }
    if (t.contains('c200') || t.contains('superia') || t.contains('astia') || t.contains('reala')) {
      return const PresetGuideInfo(
        shortTag: '清新富士日常',
        summary: '典型日系富士胶卷发色，淡青绿阴影配通透肤色，轻松拍出清爽治愈的生活碎片',
        toneStyle: '标志性富士微青绿基底，肤色干净红润，整体明快轻盈不厚重',
        lightTip: '晴天与柔和阴天皆宜，绿植、街道、咖啡店和日常人像都很耐看',
        scenes: ['日系日常', '校园街拍', '咖啡探店', '清新旅拍'],
      );
    }
    if (t.contains('classic chrome') || t.contains('chrome')) {
      return const PresetGuideInfo(
        shortTag: '经典人文扫街',
        summary: '低饱和偏硬朗的纪实色调，弱化杂色突出光影结构，街头人文与建筑摄影首选',
        toneStyle: '红绿降饱和、天空偏沉稳青灰，暗部扎实有层次，自带杂志纪实高级感',
        lightTip: '强光影街道、阴天城市、金属玻璃建筑与人文特写表现极佳',
        scenes: ['街头人文', '建筑几何', '纪实扫街', '阴天出片'],
      );
    }
    if (t.contains('classic neg') || t.contains('negative')) {
      return const PresetGuideInfo(
        shortTag: '复古撞色负片',
        summary: '高辨识度复古青红负片，明暗反差鲜明、色彩带一丝青冷怀旧，随拍就有故事感',
        toneStyle: '阴影偏复古青绿、高光暖橘微红，色彩张力强而不过分鲜艳',
        lightTip: '老街、斑驳墙面、阴雨天或下午斜阳，搭配轻颗粒质感更佳',
        scenes: ['复古街拍', '情绪纪实', '港风老城', '阴天大片'],
      );
    }
    if (t.contains('acros') || t.contains('neopan') || t.contains('hp5') || t.contains('tri-x') || t.contains('t-max') || t.contains('delta') || t.contains('ilford') || t.contains('apx')) {
      return const PresetGuideInfo(
        shortTag: '银盐质感黑白',
        summary: '经典银盐黑白胶卷阶调，黑位深沉干净、中灰过渡绵密，把注意力彻底留给光影与情绪',
        toneStyle: '经典黑白反差曲线，高光细节保留良好，暗部层次扎实有雕塑感',
        lightTip: '强侧光、逆光剪影、雨天反光或高对比建筑光影最容易拍出震撼感',
        scenes: ['人文黑白', '建筑线条', '情绪肖像', '极简构图'],
      );
    }
    if (t.contains('polaroid') || t.contains('instax') || t.contains('fp-100') || t.contains('sx-70') || t.contains('px-') || t.contains('time zero') || category == 'instant') {
      return const PresetGuideInfo(
        shortTag: '复古拍立得色',
        summary: '一次成像拍立得独有的柔和褪色与复古偏色，温暖怀旧、仪式感十足',
        toneStyle: '黑位略抬起呈柔和褪色感，高光暖奶油或微青复古偏移，反差温和亲切',
        lightTip: '聚会纪念、咖啡馆、晴天出游或闪光灯近拍，搭配「拍立得」白框绝配',
        scenes: ['聚会纪念', '复古日常', '探店打卡', '胶片日记'],
      );
    }
    if (t.contains('agfa')) {
      return const PresetGuideInfo(
        shortTag: '明快德系暖红',
        summary: '爱克发胶卷标志性明亮暖红与活泼对比，色彩复古鲜明，很有欧系老电影烟火气',
        toneStyle: '红橙黄发色明快讨喜，绿色略深沉，画面对比利落有复古冲击力',
        lightTip: '晴天市集、红色招牌、街角小店与复古穿搭效果极佳',
        scenes: ['复古市井', '色彩街拍', '晴天人文', '欧系复古'],
      );
    }
    if (t.contains('teal') || t.contains('orange')) {
      return const PresetGuideInfo(
        shortTag: '好莱坞青橙调',
        summary: '经典电影青橙冷暖分离，暗部深青、高光与肤色暖橙，视觉冲击力强且立体感十足',
        toneStyle: '强冷暖互补分离，蓝色向青绿偏移，肤色与灯光向暖橘聚拢',
        lightTip: '城市夜景、霓虹街道、黄昏落日与人像特写极具大片气质',
        scenes: ['电影夜景', '都市车流', '落日人像', '大片直出'],
      );
    }
    if (t.contains('bleach')) {
      return const PresetGuideInfo(
        shortTag: '硬朗漂白绕过',
        summary: '电影暗房漂白绕过工艺，低饱和、高反差、冷峻金属质感，适合硬派街拍与情绪大片',
        toneStyle: '大幅收敛饱和度同时强化明暗反差，金属与阴影质感极其冷峻锐利',
        lightTip: '阴天、工业风建筑、强光影街头、机车与暗调人像最搭',
        scenes: ['硬派扫街', '工业建筑', '暗调情绪', '理光风格'],
      );
    }
    if (t.contains('japan') || t.contains('hidamari') || t.contains('air green') || t.contains('kyoto') || t.contains('tokyo') || t.contains('pastel') || t.contains('cream') || category == 'fresh') {
      return const PresetGuideInfo(
        shortTag: '通透日系清新',
        summary: '柔和空气感日系清新色调，高光通透、阴影清淡不闷，极适合晴日少女与生活记录',
        toneStyle: '低对比明亮通透，青蓝与浅绿柔和纯净，肤色干净显白',
        lightTip: '晴天逆光、浅色室内、海边或绿植公园，曝光偏亮 +0.3 EV 更显清透',
        scenes: ['日系人像', '清甜约拍', '绿植公园', '清新旅拍'],
      );
    }
    if (t.contains('bluehour') || t.contains('blue hour') || t.contains('dusk') || t.contains('night') || t.contains('neon') || t.contains('cyber')) {
      return const PresetGuideInfo(
        shortTag: '蓝调夜色氛围',
        summary: '专为黄昏蓝调时刻与霓虹夜景调校，深邃蓝青天空映衬温暖灯火，夜拍情绪直接拉满',
        toneStyle: '冷蓝暗部纯净不脏，暖红/霓虹高光保留浓郁饱和与平滑过渡',
        lightTip: '日落后半小时蓝调时刻、商业街霓虹、雨夜街道表现最出色',
        scenes: ['蓝调黄昏', '霓虹夜景', '城市天际线', '夜街人像'],
      );
    }
    if (t.contains('autumn') || t.contains('amber') || t.contains('sunset') || t.contains('warm') || t.contains('golden') || t.contains('cafe') || t.contains('boho')) {
      return const PresetGuideInfo(
        shortTag: '暖金焦糖氛围',
        summary: '浓郁温暖的焦糖琥珀与落日暖金，画面温柔治愈，适合秋日、咖啡馆与温暖情绪人像',
        toneStyle: '整体偏暖金棕，高光带柔和琥珀色泽，暗部温润不生硬',
        lightTip: '下午斜阳、落日逆光、木质咖啡店与秋日银杏枫叶最佳',
        scenes: ['落日余晖', '咖啡探店', '秋日风景', '温暖人像'],
      );
    }
    if (t.contains('leica') || t.contains('ricoh') || t.contains('gr') || t.contains('street')) {
      return const PresetGuideInfo(
        shortTag: '油润德味扫街',
        summary: '致敬经典旁轴与街拍名机的深沉油润质感，明暗反差干脆利落，光影层次极强',
        toneStyle: '扎实暗部配微润高光，红色与深蓝浓而不俗，极具街头立体雕塑感',
        lightTip: '晴天硬光阴影、街角局部光束或雨后反光路面最为出彩',
        scenes: ['人文扫街', '光影街头', '复古建筑', '纪实抓拍'],
      );
    }
    if (t.contains('flash') || t.contains('party')) {
      return const PresetGuideInfo(
        shortTag: '复古直闪胶片',
        summary: '模拟复古胶片卡片机直闪质感，主体清晰明亮、背景深沉复古，派对夜拍潮感十足',
        toneStyle: '明暗对比干脆，高光略带暖白胶片光泽，暗部扎实有复古颗粒氛围',
        lightTip: '夜晚配合机顶闪光灯、派对室内或复古街景直拍极有味道',
        scenes: ['夜间直闪', '复古派对', '潮流穿搭', '暗光抓拍'],
      );
    }
    if (t.contains('filmic') || t.contains('cine') || t.contains('movie') || category == 'movie' || category == 'cinema') {
      return const PresetGuideInfo(
        shortTag: '叙事电影氛围',
        summary: '柔和而有层次的电影级色彩曲线，压住杂乱高饱和、突出光影与情绪叙事',
        toneStyle: '影院级柔和反差，暗部略带冷青或深绿基调，肤色自然立体',
        lightTip: '侧逆光、走廊窗光、阴天街头或城市黄昏，搭配宽银幕裁切质感翻倍',
        scenes: ['电影感直出', '情绪人像', '城市叙事', '旅拍记录'],
      );
    }
    if (t.contains('bw') || t.contains('mono') || t.contains('noir') || t.contains('achrom') || category == 'bw') {
      return const PresetGuideInfo(
        shortTag: '经典高质黑白',
        summary: '纯净利落的黑白影调，舍弃色彩干扰，用明暗线条和灰阶张力讲故事',
        toneStyle: '黑位深沉、白位通透，中间灰阶层次丰富自然',
        lightTip: '明暗对比强烈的建筑、街头剪影与人物情绪特写最佳',
        scenes: ['黑白人文', '光影建筑', '情绪肖像', '极简静物'],
      );
    }
    if (t.contains('portrait') || t.contains('skin') || t.contains('love') || t.contains('soft') || category == 'portrait') {
      return const PresetGuideInfo(
        shortTag: '温柔质感人像',
        summary: '针对亚洲肤色与柔和光影优化的人像配方，去黄提亮、过渡自然，近景特写很讨喜',
        toneStyle: '柔和对比与干净肤色还原，高光润泽不惨白，背景杂色克制收敛',
        lightTip: '窗光、阴天户外、逆光发丝或柔和补光环境下效果最好',
        scenes: ['人像约拍', '温柔特写', '室内窗光', '日常写真'],
      );
    }
    if (t.contains('fade') || t.contains('vintage') || t.contains('retro') || t.contains('nostalg') || category == 'vintage') {
      return const PresetGuideInfo(
        shortTag: '怀旧复古胶片',
        summary: '自带时间滤镜的复古褪色调色，温和低反差配怀旧暖意，日常建筑与生活都显故事感',
        toneStyle: '轻度褪色黑位配复古暖黄或微青偏移，质感柔和耐看',
        lightTip: '老城区、晴天午后、咖啡书店与复古穿搭最合拍',
        scenes: ['复古街拍', '怀旧日常', '老街建筑', '生活记录'],
      );
    }
    if (category == 'slide') {
      return const PresetGuideInfo(
        shortTag: '通透反转正片',
        summary: '经典正片反转卷风格，色彩扎实明快、通透度高，风光与旅拍色彩还原极有质感',
        toneStyle: '反差清晰利落，天空与绿植色彩通透纯净，无浑浊灰雾感',
        lightTip: '晴天、多云风光与户外旅行打卡表现最稳定',
        scenes: ['风光旅拍', '晴天建筑', '自然山水', '色彩记录'],
      );
    }
    if (category == 'negative') {
      return const PresetGuideInfo(
        shortTag: '自然胶片负片',
        summary: '经典彩色负片宽容度与柔和色阶，高光宽容耐拉、肤色温和自然，适合全场景挂机',
        toneStyle: '温和胶片反差与自然暖色倾向，暗部柔润不死黑',
        lightTip: '日光户外、窗光人像与日常随拍都能稳定出片',
        scenes: ['全能挂机', '日常人像', '街头漫步', '旅行记录'],
      );
    }

    // Fallback tailored to Cloud vs LUT
    final cleanSub = subtitle.contains('·') ? subtitle.split('·').last.trim() : '';
    final fallbackTag = (cleanSub.isNotEmpty && cleanSub.length <= 7 && !RegExp(r'^[A-Za-z0-9\s\-_./]+$').hasMatch(cleanSub))
        ? cleanSub
        : (isCloud ? '特色云创直出' : '特色胶片调色');
    return PresetGuideInfo(
      shortTag: fallbackTag,
      summary: isCloud
          ? '精选尼康云创创作者直出配方，1KB 无线秒推机身，兼顾独特氛围与自然色彩层次'
          : '精选胶片风格 3D LUT 预设，支持 1KB 无线秒推或 16.5MB 满血精度直出',
      toneStyle: '均衡胶片影调与特色色彩偏移，在机身直出下保持自然肤色与清晰层次',
      lightTip: '日常自然光、窗光或城市街景均可直接试色，可配合「色彩强度」滑块自由调节浓淡',
      scenes: const ['日常挂机', '旅行街拍', '人像风景', '氛围直出'],
    );
  }
}
