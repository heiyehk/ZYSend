import 'dart:math';
import 'dart:ui';

class _AliasPool {
  const _AliasPool({
    required this.first,
    required this.second,
    this.separator = '',
  });

  final List<String> first;
  final List<String> second;
  final String separator;
}

const _zhHansPool = _AliasPool(
  first: [
    '星云',
    '晨光',
    '极光',
    '清风',
    '微光',
    '蓝鲸',
    '银杏',
    '松果',
    '山茶',
    '云雀',
    '琥珀',
    '青羽',
    '潮汐',
    '霜降',
    '初晴',
    '远帆',
  ],
  second: [
    '白鹭',
    '纸鸢',
    '海豚',
    '信使',
    '快艇',
    '灯塔',
    '流星',
    '飞羽',
    '松鼠',
    '雨燕',
    '驿站',
    '渡船',
    '风铃',
    '帆影',
    '木棉',
    '知更',
  ],
);

const _zhHantPool = _AliasPool(
  first: [
    '星雲',
    '晨光',
    '極光',
    '清風',
    '微光',
    '藍鯨',
    '銀杏',
    '松果',
    '山茶',
    '雲雀',
    '琥珀',
    '青羽',
    '潮汐',
    '霜降',
    '初晴',
    '遠帆',
  ],
  second: [
    '白鷺',
    '紙鳶',
    '海豚',
    '信使',
    '快艇',
    '燈塔',
    '流星',
    '飛羽',
    '松鼠',
    '雨燕',
    '驛站',
    '渡船',
    '風鈴',
    '帆影',
    '木棉',
    '知更',
  ],
);

const _enPool = _AliasPool(
  first: [
    'Silver',
    'Amber',
    'Misty',
    'Azure',
    'Velvet',
    'Cedar',
    'Aurora',
    'Coastal',
    'Sunlit',
    'Zephyr',
    'Indigo',
    'Dewdrop',
    'Starlit',
    'Breezy',
    'Coral',
    'Solstice',
  ],
  second: [
    'Heron',
    'Lantern',
    'Kite',
    'Dolphin',
    'Courier',
    'Harbor',
    'Comet',
    'Swift',
    'Sparrow',
    'Ferry',
    'Beacon',
    'Chime',
    'Skiff',
    'Robin',
    'Finch',
    'Voyager',
  ],
  separator: ' ',
);

const _jaPool = _AliasPool(
  first: [
    '朝霧の',
    '潮風の',
    '星屑の',
    '薄明の',
    '青嵐の',
    '琥珀の',
    '木漏れ日の',
    '白波の',
    '銀杏の',
    '初晴れの',
    '凪の',
    '夕凪の',
    '雪解けの',
    '花風の',
    '月影の',
    '遠帆の',
  ],
  second: [
    '白鷺',
    '灯台',
    '紙飛行機',
    '海豚',
    '流星',
    '渡り鳥',
    '帆船',
    '風鈴',
    '小舟',
    '雨燕',
    '飛脚',
    '木霊',
    '知更鳥',
    '星舟',
    '雲雀',
    '灯火',
  ],
);

const _koPool = _AliasPool(
  first: [
    '새벽',
    '은빛',
    '윤슬',
    '솔바람',
    '노을',
    '별빛',
    '청람',
    '호박빛',
    '안개',
    '물결',
    '여명',
    '하늘빛',
    '이슬',
    '산들',
    '봄비',
    '달빛',
  ],
  second: [
    '백로',
    '등대',
    '종이연',
    '돌고래',
    '유성',
    '돛단배',
    '풍경',
    '제비',
    '나룻배',
    '전령',
    '종달새',
    '물새',
    '별배',
    '등불',
    '산새',
    '갈매기',
  ],
  separator: ' ',
);

// Spanish uses noun + invariable/prepositional phrase to stay grammatically sound.
const _esPool = _AliasPool(
  first: [
    'Garza',
    'Faro',
    'Cometa',
    'Delfín',
    'Velero',
    'Brisa',
    'Golondrina',
    'Barca',
    'Linterna',
    'Lucero',
    'Alondra',
    'Estela',
    'Gaviota',
    'Caracola',
    'Paloma',
    'Estrella',
  ],
  second: [
    'del Alba',
    'de Ámbar',
    'de Plata',
    'de Niebla',
    'del Viento',
    'de Zafiro',
    'Estelar',
    'de Rocío',
    'Austral',
    'de Coral',
    'del Mar',
    'de Luna',
    'de Jade',
    'del Sur',
    'Celeste',
    'del Norte',
  ],
  separator: ' ',
);

// French uses noun + prepositional phrase to avoid gender/agreement mismatches.
const _frPool = _AliasPool(
  first: [
    'Héron',
    'Phare',
    'Cerf-volant',
    'Dauphin',
    'Voilier',
    'Comète',
    'Hirondelle',
    'Lanterne',
    'Carillon',
    'Navire',
    'Alouette',
    'Ruisseau',
    'Étoile',
    'Brise',
    'Goéland',
    'Messager',
  ],
  second: [
    "d'Aurore",
    "d'Ambre",
    "d'Argent",
    'de Brume',
    'des Vents',
    "d'Azur",
    'de Nacre',
    'des Étoiles',
    'de Rosée',
    'du Matin',
    'de Corail',
    'des Îles',
    'de Lune',
    'du Large',
    'de Jade',
    'du Zéphyr',
  ],
  separator: ' ',
);

const _dePool = _AliasPool(
  first: [
    'Morgen',
    'Silber',
    'Bernstein',
    'Nordlicht',
    'Meeres',
    'Sternen',
    'Nebel',
    'Wind',
    'Sommer',
    'Azur',
    'Tau',
    'Wolken',
    'Abend',
    'Küsten',
    'Sonnen',
    'Feder',
  ],
  second: [
    'reiher',
    'turm',
    'drachen',
    'segler',
    'stern',
    'schwalbe',
    'fähre',
    'glocke',
    'bote',
    'falke',
    'licht',
    'kahn',
    'lerche',
    'welle',
    'wind',
    'laterne',
  ],
);

// Portuguese uses noun + prepositional phrase to stay gender-agnostic.
const _ptPool = _AliasPool(
  first: [
    'Garça',
    'Farol',
    'Pipa',
    'Golfinho',
    'Veleiro',
    'Cometa',
    'Andorinha',
    'Lanterna',
    'Sino',
    'Barco',
    'Cotovia',
    'Brisa',
    'Gaivota',
    'Estrela',
    'Mensageiro',
    'Horizonte',
  ],
  second: [
    'da Aurora',
    'de Âmbar',
    'de Prata',
    'de Névoa',
    'dos Ventos',
    'de Safira',
    'das Estrelas',
    'de Orvalho',
    'da Manhã',
    'de Coral',
    'do Mar',
    'de Luar',
    'de Jade',
    'da Maré',
    'do Sul',
    'da Brisa',
  ],
  separator: ' ',
);

// Russian uses masculine adjectives with masculine nouns for agreement.
const _ruPool = _AliasPool(
  first: [
    'Серебряный',
    'Янтарный',
    'Утренний',
    'Полярный',
    'Лазурный',
    'Тихий',
    'Звёздный',
    'Морской',
    'Лёгкий',
    'Светлый',
    'Облачный',
    'Туманный',
    'Весенний',
    'Солнечный',
    'Небесный',
    'Дальний',
  ],
  second: [
    'Маяк',
    'Парус',
    'Стриж',
    'Дельфин',
    'Фонарь',
    'Ветер',
    'Корабль',
    'Гонец',
    'Жаворонок',
    'Журавль',
    'Берег',
    'Рассвет',
    'Огонёк',
    'Чёлн',
    'Сокол',
    'Поток',
  ],
  separator: ' ',
);

// Arabic uses poetic idafa (noun + definite genitive) phrases.
const _arPool = _AliasPool(
  first: [
    'منارة',
    'نورس',
    'شراع',
    'نجمة',
    'نسيم',
    'قارب',
    'فانوس',
    'سحابة',
    'موجة',
    'رسالة',
    'عصفور',
    'يمامة',
    'شمعة',
    'واحة',
    'لؤلؤة',
    'بوصلة',
  ],
  second: [
    'الفجر',
    'العنبر',
    'الفضة',
    'الضباب',
    'النسيم',
    'البحر',
    'النجوم',
    'الندى',
    'الصباح',
    'المرجان',
    'القمر',
    'الأفق',
    'الغيوم',
    'الشفق',
    'السماء',
    'الموج',
  ],
  separator: ' ',
);

_AliasPool _poolForLocale(Locale? locale) {
  if (locale == null) return _zhHansPool;
  final lang = locale.languageCode.toLowerCase();
  if (lang == 'zh') {
    final script = locale.scriptCode?.toLowerCase();
    final country = locale.countryCode?.toUpperCase();
    if (script == 'hant' ||
        country == 'TW' ||
        country == 'HK' ||
        country == 'MO') {
      return _zhHantPool;
    }
    return _zhHansPool;
  }
  return switch (lang) {
    'en' => _enPool,
    'ja' => _jaPool,
    'ko' => _koPool,
    'es' => _esPool,
    'fr' => _frPool,
    'de' => _dePool,
    'pt' => _ptPool,
    'ru' => _ruPool,
    'ar' => _arPool,
    _ => _enPool,
  };
}

/// Generates a poetic, culturally natural random device alias for [locale].
String generateFriendlyDeviceAlias({
  Random? random,
  Locale? locale,
}) {
  final rng = random ?? Random();
  final pool = _poolForLocale(locale);
  final a = pool.first[rng.nextInt(pool.first.length)];
  final b = pool.second[rng.nextInt(pool.second.length)];
  return '$a${pool.separator}$b';
}
