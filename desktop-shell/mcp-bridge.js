const http = require('node:http');
const fs = require('node:fs/promises');
const path = require('node:path');
const crypto = require('node:crypto');

const DEFAULT_MCP_PORT = 41835;
const MAX_ACTIVITY_ENTRIES = 500;
const COMMAND_TIMEOUT_MS = 120000;
const MAX_REQUEST_BODY_BYTES = 64 * 1024 * 1024;
const MAX_IMPORT_IMAGE_BYTES = 40 * 1024 * 1024;
const MAX_IMPORT_SCRIPT_BYTES = 16 * 1024 * 1024;

const MUTATING_TOOLS = new Set([
  'create_project',
  'open_project',
  'rename_project',
  'delete_project',
  'save_project',
  'import_images',
  'insert_images',
  'replace_page_image',
  'reorder_pages',
  'delete_page',
  'select_page',
  'set_page_approved',
  'import_bcs_script',
  'add_bubble',
  'update_bubble',
  'batch_update_bubbles',
  'delete_bubble',
  'duplicate_bubble',
  'reorder_bubbles',
  'auto_relayout',
  'add_sticker_from_file',
  'update_sticker',
  'delete_sticker',
  'import_custom_bubble_image',
  'update_custom_bubble',
  'create_custom_bubble_from_recipe',
  'import_custom_bubble_pack',
  'export_custom_bubble_pack',
  'delete_custom_bubble',
  'set_ai_bubble_policy',
  'create_custom_tail',
  'import_custom_tail_image',
  'update_custom_tail',
  'import_custom_tail_pack',
  'export_custom_tail_pack',
  'delete_custom_tail',
  'undo',
  'redo',
  'export_rendered_pages',
]);

const TOOL_CATEGORIES = {
  get_app_state: 'app',
  list_projects: 'project',
  create_project: 'project',
  open_project: 'project',
  rename_project: 'project',
  delete_project: 'project',
  save_project: 'project',
  list_pages: 'page',
  import_images: 'page',
  insert_images: 'page',
  replace_page_image: 'page',
  reorder_pages: 'page',
  delete_page: 'page',
  select_page: 'page',
  set_page_approved: 'page',
  render_page_preview: 'page',
  export_bcs_script: 'script',
  import_bcs_script: 'script',
  list_bubbles: 'bubble',
  add_bubble: 'bubble',
  update_bubble: 'bubble',
  batch_update_bubbles: 'bubble',
  delete_bubble: 'bubble',
  duplicate_bubble: 'bubble',
  reorder_bubbles: 'bubble',
  auto_relayout: 'bubble',
  list_stickers: 'sticker',
  add_sticker_from_file: 'sticker',
  update_sticker: 'sticker',
  delete_sticker: 'sticker',
  list_custom_bubbles: 'custom_bubble',
  import_custom_bubble_image: 'custom_bubble',
  update_custom_bubble: 'custom_bubble',
  preview_custom_bubble: 'custom_bubble',
  create_custom_bubble_from_recipe: 'custom_bubble',
  import_custom_bubble_pack: 'custom_bubble',
  export_custom_bubble_pack: 'custom_bubble',
  delete_custom_bubble: 'custom_bubble',
  get_ai_bubble_policy: 'custom_bubble',
  set_ai_bubble_policy: 'custom_bubble',
  list_custom_tails: 'custom_tail',
  create_custom_tail: 'custom_tail',
  import_custom_tail_image: 'custom_tail',
  update_custom_tail: 'custom_tail',
  preview_custom_tail: 'custom_tail',
  import_custom_tail_pack: 'custom_tail',
  export_custom_tail_pack: 'custom_tail',
  delete_custom_tail: 'custom_tail',
  undo: 'history',
  redo: 'history',
  export_rendered_pages: 'export',
  get_agent_activity_log: 'audit',
};

const BUBBLE_SHAPE_ENUM = [
  'ellipse',
  'rounded',
  'thought',
  'shout',
  'whisper',
  'plainText',
  'softGlow',
  'wavy',
  'flash',
  'gloom',
  'electric',
  'custom',
];

const TAIL_DIRECTION_ENUM = ['upLeft', 'upRight', 'downLeft', 'downRight'];
const TAIL_STYLE_ENUM = ['auto', 'none', 'curved', 'sharp', 'wavy', 'electric', 'thought', 'custom'];
const TEXT_ALIGN_ENUM = ['left', 'center', 'right'];
const TEXT_SIZE_MODE_ENUM = ['fit', 'fixed'];

const COMBO_TAIL_PROPERTIES = {
  supportsTail: {
    type: 'boolean',
    description: '组合形态：false = 纯气泡框（无尾巴/原图自带尖角），true = 气泡框 + 专属尾巴完整组合',
  },
  defaultTailStyle: {
    type: 'string',
    enum: ['curved', 'sharp', 'wavy', 'electric', 'thought', 'custom'],
    description: '组合绑定的默认尾巴样式（传入非 none 值时自动启用 supportsTail=true）',
  },
  defaultCustomTailStyleId: {
    type: 'string',
    description: '当 defaultTailStyle 为 custom 时绑定的自定义尾巴 ID（传入后自动绑定该尾巴形成「框+尾」组合，分享包会自动内嵌）',
  },
  customTail: {
    type: 'object',
    description: '可选：一步内联创建并绑定一款新自定义尾巴到此气泡组合（支持 preset/mode/leftPoints/rightPoints/beadShape/beadCount/tipOrnament/fillColor/strokeColor 等 create_custom_tail 配方字段）',
  },
  defaultTailLength: { type: 'number', description: '组合默认尾巴长度倍率（0.35–2.8，默认 1.0）' },
  defaultTailBend: { type: 'number', description: '组合默认尾巴弯度（-1.2 到 1.2，默认 0）' },
  defaultTailWidth: { type: 'number', description: '组合默认尾根粗细倍率（0.45–2.4，默认 1.0）' },
};

const BUBBLE_PATCH_PROPERTIES = {
  text: { type: 'string', description: '气泡字幕正文（支持 \\n 换行）' },
  speaker: { type: 'string', description: '说话人标注（可选）' },
  x: { type: 'number', description: '左上角 X 坐标（原图像素）' },
  y: { type: 'number', description: '左上角 Y 坐标（原图像素）' },
  width: { type: 'number', description: '气泡宽度（原图像素）' },
  height: { type: 'number', description: '气泡高度（原图像素）' },
  shape: {
    type: 'string',
    enum: BUBBLE_SHAPE_ENUM,
    description: '气泡样式：ellipse/rounded/thought/shout/whisper/plainText/softGlow/wavy/flash/gloom/electric/custom',
  },
  customBubbleStyleId: {
    type: 'string',
    description: '当 shape 为 custom 时指定的自定义气泡样式 ID',
  },
  tailDirection: {
    type: 'string',
    enum: TAIL_DIRECTION_ENUM,
    description: '尾巴指向方向：upLeft/upRight/downLeft/downRight',
  },
  tailStyle: {
    type: 'string',
    enum: TAIL_STYLE_ENUM,
    description: '尾巴样式：auto(默认)/none(无尾)/curved(弯尾)/sharp(尖尾)/wavy(波浪尾)/electric(闪电尾)/thought(圆珠尾)/custom(自定义尾巴，需配合 customTailStyleId)',
  },
  customTailStyleId: {
    type: 'string',
    description: '当 tailStyle 为 custom 时指定的自定义尾巴样式 ID（传入后也会自动切为 custom）',
  },
  tailLength: {
    type: 'number',
    description: '尾巴长度倍率（0.35–2.8，默认 1.0）',
  },
  tailTipOffsetX: {
    type: ['number', 'null'],
    description: '自由尾尖 X 偏移（相对气泡中心归一化宽度倍率，-4.5 到 4.5；传 null 重置为自动）',
  },
  tailTipOffsetY: {
    type: ['number', 'null'],
    description: '自由尾尖 Y 偏移（相对气泡中心归一化高度倍率，-4.5 到 4.5；传 null 重置为自动）',
  },
  tailBaseAngle: {
    type: ['number', 'null'],
    description: '尾根沿气泡边缘附着角度（弧度，-π 到 π；传 null 自动朝向尾尖）',
  },
  tailBend: {
    type: 'number',
    description: '尾巴弯曲弧度（-1.2 左弯 ~ 0 笔直 ~ 1.2 右弯，默认 0）',
  },
  tailWidth: {
    type: 'number',
    description: '尾根粗细倍率（0.45–2.4，默认 1.0）',
  },
  resetTail: {
    type: 'boolean',
    description: '设为 true 时一键重置尾巴位置、角度、弯度、宽度与长度回默认状态',
  },
  fontFamily: { type: 'string', description: '字体名称（如 思源黑体、霞鹜文楷 等）' },
  fontColor: { type: 'string', description: '文字颜色十六进制，如 #141518' },
  fontSize: { type: 'number', description: '字号（8–200）' },
  textSizeMode: {
    type: 'string',
    enum: TEXT_SIZE_MODE_ENUM,
    description: '字号模式：fit（自动挡）或 fixed（手动挡）',
  },
  lineHeight: { type: 'number', description: '行距（0.8–3.0，默认 1.25）' },
  letterSpacing: { type: 'number', description: '字距（-4 到 20，默认 0）' },
  strokeWidth: { type: 'number', description: '气泡边框描边宽度（0–24，默认 3）' },
  textStrokeWidth: { type: 'number', description: '文字描边宽度（0–24，默认 0）' },
  textStrokeColor: { type: 'string', description: '文字描边颜色，如 #FFFFFF' },
  textAlign: {
    type: 'string',
    enum: TEXT_ALIGN_ENUM,
    description: '文字对齐：left/center/right',
  },
  fillOpacity: { type: 'number', description: '气泡白底透明度（0.0–1.0）' },
};

const MCP_TOOLS = [
  {
    name: 'get_app_state',
    description: '获取浪白漫画字幕工坊当前实时状态（所在界面、打开的工程、页数、当前选中页与气泡、撤销栈深度、已安装自定义气泡数量等）。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'list_projects',
    description: '列出软件中所有本地工程（含 projectId、名称、更新时间、是否已有保存数据）。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'create_project',
    description: '创建新的本地漫画工程，并默认自动打开进入工作区。',
    inputSchema: {
      type: 'object',
      required: ['name'],
      properties: {
        name: { type: 'string', description: '工程名称' },
        open: { type: 'boolean', description: '创建后是否立即打开工作区（默认 true）' },
      },
    },
  },
  {
    name: 'open_project',
    description: '打开已有工程进入工作区，可按 projectId 或工程名称匹配。',
    inputSchema: {
      type: 'object',
      properties: {
        projectId: { type: 'string', description: '工程 ID（优先）' },
        name: { type: 'string', description: '工程名称（无 projectId 时按名称查找）' },
      },
    },
  },
  {
    name: 'rename_project',
    description: '重命名指定工程（若未传 projectId 则重命名当前打开的工程）。',
    inputSchema: {
      type: 'object',
      required: ['name'],
      properties: {
        projectId: { type: 'string', description: '目标工程 ID（可选，默认当前工程）' },
        name: { type: 'string', description: '新工程名称' },
      },
    },
  },
  {
    name: 'delete_project',
    description: '永久删除指定本地工程（高权限操作，会记录在 AI 操作日志中）。',
    inputSchema: {
      type: 'object',
      required: ['projectId'],
      properties: {
        projectId: { type: 'string', description: '要删除的工程 ID' },
      },
    },
  },
  {
    name: 'save_project',
    description: '立即将当前工作区的修改持久化保存到本地工程存储。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'list_pages',
    description: '列出当前工程的所有图片页（序号、pageId、文件名、原图尺寸、气泡数、贴图数、是否已核对）。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'import_images',
    description: '从本机磁盘绝对路径批量导入漫画图片并追加到当前工程末尾（可自动记录撤销点）。',
    inputSchema: {
      type: 'object',
      required: ['filePaths'],
      properties: {
        filePaths: {
          type: 'array',
          items: { type: 'string' },
          description: '图片文件的本机绝对路径列表（PNG/JPG/WebP 等）',
        },
        naturalSort: { type: 'boolean', description: '导入前是否按自然文件名排序（默认 false 保持传入顺序）' },
      },
    },
  },
  {
    name: 'insert_images',
    description: '在指定索引位置插入一张或多张本机图片（例如在两张图中间插入，index=0 表示插到最前面）。',
    inputSchema: {
      type: 'object',
      required: ['filePaths', 'index'],
      properties: {
        filePaths: {
          type: 'array',
          items: { type: 'string' },
          description: '要插入的图片绝对路径列表',
        },
        index: { type: 'integer', description: '0-based 插入位置索引（0 表示最前，等于当前页数表示末尾）' },
      },
    },
  },
  {
    name: 'replace_page_image',
    description: '替换指定页面的原图，支持保留并按比例适配已有气泡字幕与贴图。',
    inputSchema: {
      type: 'object',
      required: ['filePath'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（可选，默认当前页）' },
        pageId: { type: 'string', description: '页面 ID（优先于 pageIndex）' },
        filePath: { type: 'string', description: '新图片的本机绝对路径' },
        keepAnnotations: { type: 'boolean', description: '是否保留并按尺寸比例适配现有气泡与贴图（默认 true）' },
      },
    },
  },
  {
    name: 'reorder_pages',
    description: '调整当前工程的图片页面顺序。支持传 pageIds 完整新顺序、orderIndices 旧索引新排列，或单页移动 fromIndex -> toIndex。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIds: {
          type: 'array',
          items: { type: 'string' },
          description: '完整的新页面 pageId 排列',
        },
        orderIndices: {
          type: 'array',
          items: { type: 'integer' },
          description: '用原 0-based 索引表示的新顺序，例如 [0, 2, 1]',
        },
        fromIndex: { type: 'integer', description: '单页移动起点索引（0-based）' },
        toIndex: { type: 'integer', description: '单页移动目标索引（0-based）' },
      },
    },
  },
  {
    name: 'delete_page',
    description: '删除当前工程中指定的图片页面。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引' },
        pageId: { type: 'string', description: '页面 ID（优先于 pageIndex）' },
      },
    },
  },
  {
    name: 'select_page',
    description: '切换工作区画布当前选中的图片页。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引' },
        pageId: { type: 'string', description: '页面 ID' },
      },
    },
  },
  {
    name: 'set_page_approved',
    description: '设置指定页面的「已核对」状态。',
    inputSchema: {
      type: 'object',
      required: ['approved'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        approved: { type: 'boolean', description: '是否标记为已核对' },
      },
    },
  },
  {
    name: 'render_page_preview',
    description: '渲染指定页面当前的带字幕成图 PNG，可保存到 outputPath 并返回图像供视觉模型直接审图。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        outputPath: { type: 'string', description: '可选：同时将渲染的 PNG 保存到该本机路径' },
        returnImage: { type: 'boolean', description: '是否在 MCP 响应中返回 image 内容块（默认 true）' },
      },
    },
  },
  {
    name: 'export_bcs_script',
    description: '导出当前工程的完整 BCS 顺序字幕脚本（默认 v3，包含气泡坐标、尾巴样式/长度、自定义气泡 ID、字号模式等全部参数）。',
    inputSchema: {
      type: 'object',
      properties: {
        version: { type: 'integer', enum: [2, 3], description: 'BCS 版本（默认 3）' },
        outputPath: { type: 'string', description: '可选：同时把脚本保存到指定本地文件路径' },
      },
    },
  },
  {
    name: 'import_bcs_script',
    description: '导入并立即应用 BCS 字幕脚本到当前工程（支持直接传 script 文本或本地 filePath，自动支持三路合并与撤销）。',
    inputSchema: {
      type: 'object',
      properties: {
        script: { type: 'string', description: 'BCS 字幕脚本全文' },
        filePath: { type: 'string', description: '本地 BCS 脚本文件绝对路径（当未传 script 时读取）' },
        applyText: { type: 'boolean', description: '是否应用字幕正文与新增/删除气泡（默认 true）' },
        applyStyle: { type: 'boolean', description: '是否应用气泡样式、字体、颜色、尾巴样式与长度（默认 true）' },
        applyGeometry: { type: 'boolean', description: '是否应用坐标与宽高矩形（默认 true）' },
      },
    },
  },
  {
    name: 'list_bubbles',
    description: '查询指定页或全工程的所有气泡详情（包含坐标、宽高、文本、样式、自定义气泡ID、尾巴方向/样式/长度、字体、字号等）。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引；省略且 allPages=true 时列出全部页，否则列出当前页' },
        pageId: { type: 'string', description: '页面 ID' },
        allPages: { type: 'boolean', description: '设为 true 时返回所有页面的气泡' },
      },
    },
  },
  {
    name: 'add_bubble',
    description: '在指定页面新增一个气泡或纯文字字幕。',
    inputSchema: {
      type: 'object',
      required: ['text'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        bubbleId: { type: 'string', description: '自定义气泡 ID（可选，不传自动生成唯一 ID）' },
        ...BUBBLE_PATCH_PROPERTIES,
      },
    },
  },
  {
    name: 'update_bubble',
    description: '修改单个气泡的任意属性（文本、位置/宽高、气泡样式、自定义气泡、尾巴方向/样式/长度、字体、字号、描边、颜色、对齐、透明度等）。',
    inputSchema: {
      type: 'object',
      properties: {
        bubbleId: { type: 'string', description: '按气泡 ID 全局定位（推荐）' },
        pageIndex: { type: 'integer', description: '按页面索引 + bubbleIndex 定位' },
        pageId: { type: 'string', description: '页面 ID' },
        bubbleIndex: { type: 'integer', description: '页面内 0-based 气泡索引' },
        ...BUBBLE_PATCH_PROPERTIES,
      },
    },
  },
  {
    name: 'batch_update_bubbles',
    description: '批量修改多个气泡的样式属性（可按 bubbleIds、单页或全工程统一修改气泡形状、尾巴样式/长度、字体、颜色、字号模式、自定义气泡等）。',
    inputSchema: {
      type: 'object',
      required: ['patch'],
      properties: {
        bubbleIds: {
          type: 'array',
          items: { type: 'string' },
          description: '限定修改的气泡 ID 列表（可选）',
        },
        pageIndex: { type: 'integer', description: '限定某页的 0-based 索引（可选）' },
        pageId: { type: 'string', description: '限定某页 ID（可选）' },
        allPages: { type: 'boolean', description: '设为 true 时应用到全工程所有气泡' },
        patch: {
          type: 'object',
          description: '要批量应用的属性补丁对象',
          properties: BUBBLE_PATCH_PROPERTIES,
        },
      },
    },
  },
  {
    name: 'delete_bubble',
    description: '删除指定气泡。',
    inputSchema: {
      type: 'object',
      properties: {
        bubbleId: { type: 'string', description: '气泡 ID（优先）' },
        pageIndex: { type: 'integer', description: '0-based 页面索引' },
        pageId: { type: 'string', description: '页面 ID' },
        bubbleIndex: { type: 'integer', description: '0-based 气泡索引' },
      },
    },
  },
  {
    name: 'duplicate_bubble',
    description: '复制指定气泡，默认向右下方偏移 24px 方便二次编辑。',
    inputSchema: {
      type: 'object',
      properties: {
        bubbleId: { type: 'string', description: '气泡 ID' },
        pageIndex: { type: 'integer', description: '0-based 页面索引' },
        pageId: { type: 'string', description: '页面 ID' },
        bubbleIndex: { type: 'integer', description: '0-based 气泡索引' },
        offsetX: { type: 'number', description: '水平偏移像素（默认 24）' },
        offsetY: { type: 'number', description: '垂直偏移像素（默认 24）' },
      },
    },
  },
  {
    name: 'reorder_bubbles',
    description: '调整某页内气泡的图层与阅读顺序。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        bubbleIds: {
          type: 'array',
          items: { type: 'string' },
          description: '该页气泡完整新 ID 顺序',
        },
        fromIndex: { type: 'integer', description: '单个气泡移动起点索引' },
        toIndex: { type: 'integer', description: '单个气泡移动目标索引' },
      },
    },
  },
  {
    name: 'auto_relayout',
    description: '对指定页或整个工程执行自动气泡排版。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '仅重排指定页（不传且 allPages!=true 时重排当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        allPages: { type: 'boolean', description: '设为 true 时重排整个工程全部页面' },
      },
    },
  },
  {
    name: 'list_stickers',
    description: '列出指定页面上的贴图/表情包元素。',
    inputSchema: {
      type: 'object',
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
      },
    },
  },
  {
    name: 'add_sticker_from_file',
    description: '从本机图片路径向指定页面添加贴图元素。',
    inputSchema: {
      type: 'object',
      required: ['filePath'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        filePath: { type: 'string', description: '贴图图片本机绝对路径' },
        x: { type: 'number', description: '左上角 X 坐标（可选，默认居中）' },
        y: { type: 'number', description: '左上角 Y 坐标（可选，默认居中）' },
        width: { type: 'number', description: '宽度像素（可选）' },
        height: { type: 'number', description: '高度像素（可选）' },
        rotation: { type: 'number', description: '旋转角度（弧度，默认 0）' },
        opacity: { type: 'number', description: '透明度（0–1，默认 1）' },
        layer: { type: 'string', enum: ['aboveBubbles', 'behindBubbles'], description: '图层层级' },
        bubbleId: { type: 'string', description: '可选：绑定裁剪到指定气泡 ID 内' },
      },
    },
  },
  {
    name: 'update_sticker',
    description: '修改页面上指定贴图元素的位置、尺寸、旋转、透明度或层级。',
    inputSchema: {
      type: 'object',
      required: ['stickerId'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        stickerId: { type: 'string', description: '贴图 ID' },
        x: { type: 'number' },
        y: { type: 'number' },
        width: { type: 'number' },
        height: { type: 'number' },
        rotation: { type: 'number' },
        opacity: { type: 'number' },
        layer: { type: 'string', enum: ['aboveBubbles', 'behindBubbles'] },
      },
    },
  },
  {
    name: 'delete_sticker',
    description: '删除页面上指定的贴图元素。',
    inputSchema: {
      type: 'object',
      required: ['stickerId'],
      properties: {
        pageIndex: { type: 'integer', description: '0-based 页面索引（默认当前页）' },
        pageId: { type: 'string', description: '页面 ID' },
        stickerId: { type: 'string', description: '贴图 ID' },
      },
    },
  },
  {
    name: 'list_custom_bubbles',
    description: '列出软件内已安装的全部自定义气泡样式（含 ID、名称、分类、作者、九宫格切片与安全文字内边距参数）。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'import_custom_bubble_image',
    description: '将任意本机图片（支持纯色底 JPG/PNG 或透明 PNG/WebP）一站式处理为完全可用的自定义气泡框：支持自动边缘漫水抠底（保留气泡内部白底）、自动裁掉多余透明边距、自动探测文字安全区与九宫格切片。导入后建议配合 preview_custom_bubble 检查效果并用 update_custom_bubble 微调。',
    inputSchema: {
      type: 'object',
      required: ['filePath', 'name'],
      properties: {
        filePath: { type: 'string', description: '原始气泡图片本机绝对路径（PNG/JPG/WebP，支持纯色底或透明底）' },
        id: { type: 'string', description: '可选：自定义唯一 ID（不传自动生成）' },
        name: { type: 'string', description: '气泡样式显示名称' },
        category: { type: 'string', description: '分类名（默认「自定义」）' },
        author: { type: 'string', description: '作者署名（可选）' },
        description: { type: 'string', description: '说明（可选）' },
        usageGuide: { type: 'string', description: '什么情况下使用（使用场景简介，会同步给 AI）' },
        allowAiUse: { type: 'boolean', description: '是否允许 AI 生成字幕时选用（默认 true）' },
        removeBackground: { type: 'boolean', description: '是否自动从图片外边缘漫水抠除纯色背景并羽化边缘（默认 false；导入白底/纯色底原图时请设为 true，不会误删封闭气泡内部白底）' },
        bgTolerance: { type: 'integer', description: '抠底色差容忍度 8–96（默认 32；有轻微 JPG 噪点时可设 42–56）' },
        trimTransparent: { type: 'boolean', description: '是否自动裁剪四周多余透明留白（默认 false；建议与 removeBackground 一同设为 true）' },
        autoDetectGuides: { type: 'boolean', description: '是否自动识别气泡内部文字安全区与九宫格切片（未手动传入 slice/textInset 参数时默认 true）' },
        scaleMode: { type: 'string', enum: ['nineSlice', 'stretch'], description: '缩放模式：nineSlice（推荐）或 stretch' },
        sliceLeft: { type: 'number', description: '九宫格左边比例（0.05–0.45，省略时自动探测）' },
        sliceRight: { type: 'number', description: '九宫格右边比例（0.05–0.45，省略时自动探测）' },
        sliceTop: { type: 'number', description: '九宫格上边比例（0.05–0.45，省略时自动探测）' },
        sliceBottom: { type: 'number', description: '九宫格下边比例（0.05–0.45，省略时自动探测）' },
        textInsetLeft: { type: 'number', description: '文字安全区左边距比例（0.02–0.42，省略时自动探测）' },
        textInsetRight: { type: 'number', description: '文字安全区右边距比例（0.02–0.42，省略时自动探测）' },
        textInsetTop: { type: 'number', description: '文字安全区上边距比例（0.02–0.42，省略时自动探测）' },
        textInsetBottom: { type: 'number', description: '文字安全区下边距比例（0.02–0.42，省略时自动探测）' },
        ...COMBO_TAIL_PROPERTIES,
        recommendedFontColor: { type: 'string', description: '建议字体颜色，如 #141518' },
        recommendedFontFamily: { type: 'string', description: '建议字体名称' },
      },
    },
  },
  {
    name: 'update_custom_bubble',
    description: '调整已有自定义气泡框的名称、适用场景、缩放模式、九宫格切片、文字安全区、尾巴开关、推荐字体/颜色，或重新执行自动抠底/裁边/自动探测安全区。',
    inputSchema: {
      type: 'object',
      required: ['styleId'],
      properties: {
        styleId: { type: 'string', description: '目标自定义气泡 ID' },
        name: { type: 'string', description: '新名称' },
        category: { type: 'string', description: '新分类' },
        author: { type: 'string', description: '作者署名' },
        usageGuide: { type: 'string', description: '什么情况下使用（同步给 AI）' },
        allowAiUse: { type: 'boolean', description: '是否允许 AI 自动选用' },
        removeBackground: { type: 'boolean', description: '设为 true 时对原图重新执行外边缘漫水抠底' },
        bgTolerance: { type: 'integer', description: '抠底色差容忍度 8–96（默认 32）' },
        trimTransparent: { type: 'boolean', description: '设为 true 时裁剪透明留白' },
        autoDetectGuides: { type: 'boolean', description: '设为 true 时自动重算文字安全区与九宫格切片' },
        scaleMode: { type: 'string', enum: ['nineSlice', 'stretch'], description: '缩放模式' },
        sliceLeft: { type: 'number', description: '九宫格左边比例（0.04–0.45）' },
        sliceRight: { type: 'number', description: '九宫格右边比例（0.04–0.45）' },
        sliceTop: { type: 'number', description: '九宫格上边比例（0.04–0.45）' },
        sliceBottom: { type: 'number', description: '九宫格下边比例（0.04–0.45）' },
        textInsetLeft: { type: 'number', description: '文字安全区左边距比例（0.02–0.45）' },
        textInsetRight: { type: 'number', description: '文字安全区右边距比例（0.02–0.45）' },
        textInsetTop: { type: 'number', description: '文字安全区上边距比例（0.02–0.45）' },
        textInsetBottom: { type: 'number', description: '文字安全区下边距比例（0.02–0.45）' },
        ...COMBO_TAIL_PROPERTIES,
        recommendedFontColor: { type: 'string', description: '推荐字体颜色 HEX（传空字符串清除）' },
        recommendedFontFamily: { type: 'string', description: '推荐字体名称' },
      },
    },
  },
  {
    name: 'preview_custom_bubble',
    description: '渲染指定自定义气泡组合（包含绑定的默认尾巴或纯气泡框本身）的实时效果预览 PNG（带示例文字、可选粉色九宫格拉伸线与蓝色文字安全区叠加），直接返回图像供多模态 Agent 视觉检验并继续用 update_custom_bubble 精调。',
    inputSchema: {
      type: 'object',
      required: ['styleId'],
      properties: {
        styleId: { type: 'string', description: '要预览的自定义气泡 ID' },
        width: { type: 'integer', description: '预览画布宽（240–1200，默认 640）' },
        height: { type: 'integer', description: '预览画布高（160–1000，默认 380）' },
        sampleText: { type: 'string', description: '放入安全区测试排版的示例台词（可选）' },
        showGuides: { type: 'boolean', description: '是否叠加显示蓝色安全区与粉色九宫格参考线（默认 true）' },
        outputPath: { type: 'string', description: '可选：同时将预览 PNG 保存到该本机路径' },
        returnImage: { type: 'boolean', description: '是否在 MCP 响应中返回 image 图像块（默认 true）' },
      },
    },
  },
  {
    name: 'import_custom_bubble_pack',
    description: '从本机 .bcs-bubble.json 或 .bcs-bubbles.json 分享包导入自定义气泡样式。',
    inputSchema: {
      type: 'object',
      required: ['filePath'],
      properties: {
        filePath: { type: 'string', description: '分享包文件绝对路径' },
      },
    },
  },
  {
    name: 'export_custom_bubble_pack',
    description: '将指定或全部自定义气泡样式导出为可分享给其他用户的 .bcs-bubble.json / .bcs-bubbles.json 文件。',
    inputSchema: {
      type: 'object',
      required: ['outputPath'],
      properties: {
        styleIds: {
          type: 'array',
          items: { type: 'string' },
          description: '要导出的自定义气泡 ID 列表；省略则导出全部自定义气泡',
        },
        packName: { type: 'string', description: '分享包名称（可选）' },
        author: { type: 'string', description: '分享包作者（可选）' },
        outputPath: { type: 'string', description: '输出文件绝对路径' },
      },
    },
  },
  {
    name: 'create_custom_bubble_from_recipe',
    description: '使用内置气泡框编辑器配方参数（基础框型、底色、描边、圆角、星芒、九宫格安全区等）直接绘制并保存一款新的自定义气泡，可自定义名字与「什么情况下使用」说明。',
    inputSchema: {
      type: 'object',
      required: ['name'],
      properties: {
        id: { type: 'string', description: '可选：唯一 ID' },
        name: { type: 'string', description: '自定义气泡名称' },
        usageGuide: { type: 'string', description: '什么情况下使用（会展示在气泡下方并同步给 AI）' },
        category: { type: 'string', description: '分类（默认「自定义」）' },
        author: { type: 'string', description: '作者署名（可选）' },
        allowAiUse: { type: 'boolean', description: '是否允许 AI 生成字幕时选用（默认 true）' },
        ...COMBO_TAIL_PROPERTIES,
        baseShape: {
          type: 'string',
          enum: ['roundedRect', 'oval', 'chamfer', 'doubleFrame', 'cloud', 'burst', 'wavy', 'softGlow', 'blank'],
          description: '基础框型',
        },
        fillColor: { type: 'string', description: '底色 HEX（默认 #FFFFFF）' },
        fillOpacity: { type: 'number', description: '底色透明度 0–1（默认 1.0）' },
        strokeColor: { type: 'string', description: '边框颜色 HEX（默认 #17181B）' },
        strokeWidth: { type: 'number', description: '边框粗细 0–24（默认 6）' },
        strokeStyle: { type: 'string', enum: ['solid', 'dashed', 'doubleLine'], description: '描边线型' },
        cornerRadius: { type: 'number', description: '圆角/切角比例 0–0.48' },
        sparkleAccents: { type: 'boolean', description: '是否叠加星芒高光点缀' },
        scaleMode: { type: 'string', enum: ['nineSlice', 'stretch'], description: '缩放模式' },
        sliceLeft: { type: 'number', description: '九宫格左切线 0.05–0.48' },
        sliceTop: { type: 'number', description: '九宫格上切线 0.05–0.48' },
        sliceRight: { type: 'number', description: '九宫格右切线 0.05–0.48' },
        sliceBottom: { type: 'number', description: '九宫格下切线 0.05–0.48' },
        textInsetLeft: { type: 'number', description: '文字安全区左留白 0.02–0.44' },
        textInsetTop: { type: 'number', description: '文字安全区上留白 0.02–0.44' },
        textInsetRight: { type: 'number', description: '文字安全区右留白 0.02–0.44' },
        textInsetBottom: { type: 'number', description: '文字安全区下留白 0.02–0.44' },
      },
    },
  },
  {
    name: 'get_ai_bubble_policy',
    description: '读取用户当前设置的「AI 允许生成的气泡白名单」（包含允许的内置气泡、自定义气泡及其「什么情况下使用」说明，以及是否开启严格限制）。在生成漫画字幕脚本前强烈建议先调用此工具！',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'set_ai_bubble_policy',
    description: '更新「AI 允许生成的气泡白名单」与严格拦截开关。',
    inputSchema: {
      type: 'object',
      properties: {
        allowedBuiltinShapes: {
          type: ['array', 'null'],
          items: { type: 'string' },
          description: '允许的内置气泡英文名列表（传 null 恢复全部 11 款）',
        },
        allowedCustomBubbleIds: {
          type: ['array', 'null'],
          items: { type: 'string' },
          description: '允许的自定义气泡 ID 列表（传 null 恢复默认按各气泡 allowAiUse 控制）',
        },
        enforceStrict: { type: 'boolean', description: '是否在脚本导入/MCP 中严格拦截未允许的气泡' },
        builtInUsageOverrides: {
          type: 'object',
          description: '按内置气泡英文名覆盖其「什么情况下使用」说明',
        },
      },
    },
  },
  {
    name: 'delete_custom_bubble',
    description: '从自定义气泡库中删除指定样式。',
    inputSchema: {
      type: 'object',
      required: ['styleId'],
      properties: {
        styleId: { type: 'string', description: '要删除的自定义气泡 ID' },
      },
    },
  },
  {
    name: 'list_custom_tails',
    description: '列出软件内已安装的全部自定义尾巴样式（含矢量塑形尾、符号串尾与透明图片尾）以及 8 款官方预设模板 key。',
    inputSchema: { type: 'object', properties: {} },
  },
  {
    name: 'create_custom_tail',
    description: '创建或更新一款可复用自定义矢量气泡尾巴（支持基于 8 款预设模板或直接编写归一化左右轮廓节点 leftPoints/rightPoints、平滑/折角、符号串尾 beadChain、尾尖挂件、独立配色与虚线描边）。创建后可在 update_bubble 中传入 tailStyle="custom" 与 customTailStyleId 应用到任意气泡。',
    inputSchema: {
      type: 'object',
      required: ['name'],
      properties: {
        id: { type: 'string', description: '可选：传入已有 tailStyleId 则更新该尾巴，省略则新建' },
        name: { type: 'string', description: '自定义尾巴名称' },
        category: { type: 'string', description: '分类名（默认「自定义」）' },
        author: { type: 'string', description: '作者署名（可选）' },
        usageGuide: { type: 'string', description: '适用场景说明' },
        preset: {
          type: 'string',
          enum: ['curved', 'electric', 'ribbon', 'jagged', 'arrow', 'forked', 'heartChain', 'starChain'],
          description: '可选：起始预设模板（再由下方字段覆盖微调）',
        },
        mode: { type: 'string', enum: ['vectorOutline', 'beadChain'], description: '模式：vectorOutline（矢量轮廓塑形）或 beadChain（符号串尾）' },
        leftPoints: {
          type: 'array',
          description: '左侧轮廓中间节点列表，格式 [[t, s], ...]，其中 t∈(0.03,0.97) 沿尾脊方向、s 为相对半宽偏移（正值向左）',
          items: { type: 'array', items: { type: 'number' } },
        },
        rightPoints: {
          type: 'array',
          description: '右侧轮廓中间节点列表，格式 [[t, s], ...]，s 为负值向右',
          items: { type: 'array', items: { type: 'number' } },
        },
        smoothCurve: { type: 'boolean', description: 'true 为平滑曲线，false 为凌厉折角' },
        beadShape: {
          type: 'string',
          enum: ['circle', 'heart', 'star', 'diamond', 'roundedSquare', 'cloudPuff'],
          description: '符号串尾形状（mode=beadChain 时生效）',
        },
        beadCount: { type: 'integer', description: '符号串数量（2–7）' },
        beadScale: { type: 'number', description: '符号串大小倍率（0.5–1.8）' },
        tipOrnament: {
          type: 'string',
          enum: ['none', 'arrow', 'heart', 'star', 'dot'],
          description: '尾尖装饰挂件',
        },
        followBubbleColors: { type: 'boolean', description: '是否自动继承宿主气泡底色与边框色（默认 true，矢量实线时自动无缝熔合）' },
        fillColor: { type: 'string', description: '独立填充色 HEX（followBubbleColors=false 时生效）' },
        strokeColor: { type: 'string', description: '独立描边色 HEX（followBubbleColors=false 时生效）' },
        strokeStyle: { type: 'string', enum: ['solid', 'dashed', 'none'], description: '描边线型：solid/dashed/none' },
      },
    },
  },
  {
    name: 'import_custom_tail_image',
    description: '从本机图片导入一款自定义图片气泡尾巴（支持自动漫水抠底、透明裁边，以及自动识别或手动指定尾根锚点 rootAnchorX/Y 与尾尖锚点 tipAnchorX/Y，自动贴合任意 360° 指向）。导入后建议调用 preview_custom_tail 检查挂接效果。',
    inputSchema: {
      type: 'object',
      required: ['filePath', 'name'],
      properties: {
        filePath: { type: 'string', description: '尾巴图片本机绝对路径（PNG/JPG/WebP）' },
        id: { type: 'string', description: '可选：自定义唯一 ID' },
        name: { type: 'string', description: '自定义尾巴名称' },
        category: { type: 'string', description: '分类（默认「自定义」）' },
        author: { type: 'string', description: '作者署名（可选）' },
        usageGuide: { type: 'string', description: '适用场景说明' },
        removeBackground: { type: 'boolean', description: '是否自动漫水抠除纯色外背景（白底/纯色底原图建议传 true）' },
        bgTolerance: { type: 'integer', description: '抠底色差容忍度 8–96（默认 32）' },
        trimTransparent: { type: 'boolean', description: '是否裁剪四周透明留白（建议传 true）' },
        autoDetectAnchors: { type: 'boolean', description: '未显式指定锚点时自动识别宽边尾根与尖端（默认 true）' },
        rootAnchorX: { type: 'number', description: '尾根锚点归一化 X（0–1，省略则自动探测）' },
        rootAnchorY: { type: 'number', description: '尾根锚点归一化 Y（0–1，省略则自动探测）' },
        tipAnchorX: { type: 'number', description: '尾尖锚点归一化 X（0–1，省略则自动探测）' },
        tipAnchorY: { type: 'number', description: '尾尖锚点归一化 Y（0–1，省略则自动探测）' },
      },
    },
  },
  {
    name: 'update_custom_tail',
    description: '修改已有自定义尾巴的名称、适用说明、图片锚点（rootAnchorX/Y、tipAnchorX/Y）、重新抠底裁边，或调整矢量轮廓/符号串尾配方。',
    inputSchema: {
      type: 'object',
      required: ['tailStyleId'],
      properties: {
        tailStyleId: { type: 'string', description: '要修改的自定义尾巴 ID' },
        name: { type: 'string', description: '新名称' },
        category: { type: 'string', description: '新分类' },
        author: { type: 'string', description: '作者署名' },
        usageGuide: { type: 'string', description: '适用场景说明' },
        removeBackground: { type: 'boolean', description: '图片尾巴：重新执行外部纯色抠底' },
        bgTolerance: { type: 'integer', description: '图片尾巴：抠底色差容忍度 8–96' },
        trimTransparent: { type: 'boolean', description: '图片尾巴：重新裁剪四周透明留白' },
        autoDetectAnchors: { type: 'boolean', description: '图片尾巴：重新自动识别尾根与尾尖锚点' },
        rootAnchorX: { type: 'number', description: '图片尾巴：尾根锚点归一化 X（0–1）' },
        rootAnchorY: { type: 'number', description: '图片尾巴：尾根锚点归一化 Y（0–1）' },
        tipAnchorX: { type: 'number', description: '图片尾巴：尾尖锚点归一化 X（0–1）' },
        tipAnchorY: { type: 'number', description: '图片尾巴：尾尖锚点归一化 Y（0–1）' },
        preset: { type: 'string', description: '矢量尾巴：套用新预设模板' },
        mode: { type: 'string', enum: ['vectorOutline', 'beadChain'], description: '矢量尾巴：模式' },
        leftPoints: { type: 'array', items: { type: 'array', items: { type: 'number' } }, description: '矢量尾巴：左侧轮廓点' },
        rightPoints: { type: 'array', items: { type: 'array', items: { type: 'number' } }, description: '矢量尾巴：右侧轮廓点' },
        smoothCurve: { type: 'boolean', description: '矢量尾巴：平滑曲线或折角' },
        beadShape: { type: 'string', enum: ['circle', 'heart', 'star', 'diamond', 'roundedSquare', 'cloudPuff'] },
        beadCount: { type: 'integer' },
        beadScale: { type: 'number' },
        tipOrnament: { type: 'string', enum: ['none', 'arrow', 'heart', 'star', 'dot'] },
        followBubbleColors: { type: 'boolean' },
        fillColor: { type: 'string' },
        strokeColor: { type: 'string' },
        strokeStyle: { type: 'string', enum: ['solid', 'dashed', 'none'] },
      },
    },
  },
  {
    name: 'preview_custom_tail',
    description: '渲染任意自定义尾巴（矢量或导入图片）挂接到真实对话气泡上的高清预览 PNG（可选绘制绿根点与青尾尖锚点），供外部 Agent 视觉验收并按需调用 update_custom_tail 精调。',
    inputSchema: {
      type: 'object',
      required: ['tailStyleId'],
      properties: {
        tailStyleId: { type: 'string', description: '自定义尾巴 ID' },
        width: { type: 'integer', description: '预览图宽（240–1000，默认 520）' },
        height: { type: 'integer', description: '预览图高（200–1000，默认 420）' },
        showAnchors: { type: 'boolean', description: '是否叠加尾根绿点与尾尖青菱形参考点（默认 true）' },
        tailDirection: { type: 'string', enum: ['downLeft', 'upLeft', 'upRight', 'downRight'], description: '预览指向方向（默认 downRight）' },
        tailLength: { type: 'number', description: '预览长度倍率（默认 1.25）' },
        tailBend: { type: 'number', description: '预览弯度（-1.2 到 1.2）' },
        tailWidth: { type: 'number', description: '预览尾根粗细倍率（默认 1.0）' },
        returnImage: { type: 'boolean', description: '是否在 MCP 响应中内联返回预览 PNG 图像（默认 true）' },
        outputPath: { type: 'string', description: '可选：同时保存预览 PNG 到本机绝对路径' },
      },
    },
  },
  {
    name: 'import_custom_tail_pack',
    description: '从本机 .bcs-tail.json / .bcs-tails.json 分享包导入自定义尾巴样式。',
    inputSchema: {
      type: 'object',
      required: ['filePath'],
      properties: {
        filePath: { type: 'string', description: '尾巴分享包绝对路径' },
      },
    },
  },
  {
    name: 'export_custom_tail_pack',
    description: '将指定或全部自定义尾巴样式导出为可分享的 .bcs-tail.json / .bcs-tails.json 文件。',
    inputSchema: {
      type: 'object',
      required: ['outputPath'],
      properties: {
        tailStyleIds: {
          type: 'array',
          items: { type: 'string' },
          description: '要导出的自定义尾巴 ID 列表；省略则导出全部',
        },
        packName: { type: 'string', description: '分享包名称（可选）' },
        author: { type: 'string', description: '作者署名（可选）' },
        outputPath: { type: 'string', description: '输出文件绝对路径' },
      },
    },
  },
  {
    name: 'delete_custom_tail',
    description: '从自定义尾巴库中删除指定样式。',
    inputSchema: {
      type: 'object',
      required: ['tailStyleId'],
      properties: {
        tailStyleId: { type: 'string', description: '要删除的自定义尾巴 ID' },
      },
    },
  },
  {
    name: 'undo',
    description: '撤销最近一次（或多次）工作区操作。',
    inputSchema: {
      type: 'object',
      properties: {
        steps: { type: 'integer', description: '撤销步数（默认 1，最大 20）' },
      },
    },
  },
  {
    name: 'redo',
    description: '重做最近撤销的（一次或多次）工作区操作。',
    inputSchema: {
      type: 'object',
      properties: {
        steps: { type: 'integer', description: '重做步数（默认 1，最大 20）' },
      },
    },
  },
  {
    name: 'export_rendered_pages',
    description: '将当前工程指定页面或全部页面批量渲染导出为高清 PNG 成图到目标目录。',
    inputSchema: {
      type: 'object',
      required: ['outputDir'],
      properties: {
        outputDir: { type: 'string', description: '输出目录绝对路径（不存在会自动创建）' },
        pageIndices: {
          type: 'array',
          items: { type: 'integer' },
          description: '可选：仅导出指定的 0-based 页面索引；省略则导出全部页面',
        },
        overwrite: { type: 'boolean', description: '是否覆盖同名已有图片（默认 true）' },
        numbered: { type: 'boolean', description: '是否在文件名前加序号前缀 0001-（默认遵循用户设置或 true）' },
        namingTemplate: { type: 'string', description: '可选：自定义导出文件名模板（如 "{1}{S}"、"P{01}{S}"、"{P}_{zN}{S}"）' },
        presetId: { type: 'string', description: '可选：使用本机已保存的导出命名预设 ID 或名称' },
        startNumber: { type: 'integer', description: '可选：配合 namingTemplate 时的起始序号（默认 1）' },
        reverseOrder: { type: 'boolean', description: '可选：配合 namingTemplate 时是否倒序编号（默认 false）' },
      },
    },
  },
  {
    name: 'get_agent_activity_log',
    description: '查询外部 Agent 对软件执行的历史操作记录日志。',
    inputSchema: {
      type: 'object',
      properties: {
        limit: { type: 'integer', description: '返回最近条数（默认 50，最大 500）' },
        onlyMutations: { type: 'boolean', description: '是否仅返回修改类操作（默认 false）' },
        tool: { type: 'string', description: '按工具名过滤（可选）' },
      },
    },
  },
];

const MCP_RESOURCES = [
  {
    uri: 'langbai://custom-bubble-spec',
    name: '自定义气泡样式导入与分享规范',
    description: '定义图片准备、九宫格切片、安全文字区域与 .bcs-bubble.json 分享包结构',
    mimeType: 'text/markdown',
  },
  {
    uri: 'langbai://activity-log',
    name: 'AI / 外部 Agent 操作记录日志',
    description: '当前持久化保存的所有外部 Agent 工具调用与变更历史',
    mimeType: 'application/json',
  },
];

function sanitizeForLog(value, depth = 0) {
  if (value === null || value === undefined) return value;
  if (typeof value === 'string') {
    if (value.length > 260) {
      return `${value.slice(0, 220)}…（共 ${value.length} 字符）`;
    }
    return value;
  }
  if (typeof value === 'number' || typeof value === 'boolean') return value;
  if (depth >= 3) return '[…]';
  if (Array.isArray(value)) {
    const trimmed = value.slice(0, 12).map((item) => sanitizeForLog(item, depth + 1));
    if (value.length > 12) trimmed.push(`…（共 ${value.length} 项）`);
    return trimmed;
  }
  if (typeof value === 'object') {
    const out = {};
    let count = 0;
    for (const [k, v] of Object.entries(value)) {
      if (k === 'imageBase64' || k === 'bytesBase64' || k === 'base64' || k === 'files') {
        if (Array.isArray(v)) {
          out[k] = `[${v.length} 个文件载荷]`;
        } else if (typeof v === 'string') {
          out[k] = `[Base64 ${v.length} chars]`;
        } else {
          out[k] = '[二进制载荷]';
        }
        continue;
      }
      if (count++ >= 24) {
        out._more = '…';
        break;
      }
      out[k] = sanitizeForLog(v, depth + 1);
    }
    return out;
  }
  return String(value);
}

function summarizeToolAction(tool, args = {}, result = null) {
  if (result && typeof result.summary === 'string' && result.summary.trim()) {
    return result.summary.trim();
  }
  switch (tool) {
    case 'get_app_state': return '读取软件当前实时状态';
    case 'list_projects': return '查询本地工程列表';
    case 'create_project': return `新建工程「${args.name || '未命名'}」`;
    case 'open_project': return `打开工程 ${args.name || args.projectId || ''}`.trim();
    case 'rename_project': return `重命名工程为「${args.name || ''}」`;
    case 'delete_project': return `删除工程 ${args.projectId || ''}`;
    case 'save_project': return '保存当前工程到本地';
    case 'list_pages': return '查看工程图片页列表';
    case 'import_images': return `批量导入 ${(args.filePaths || []).length} 张图片`;
    case 'insert_images': return `在第 ${(args.index ?? 0) + 1} 处插入 ${(args.filePaths || []).length} 张图片`;
    case 'replace_page_image': return `替换页面原图（${path.basename(String(args.filePath || ''))}）`;
    case 'reorder_pages': return '调整图片页面顺序';
    case 'delete_page': return `删除图片页 ${args.pageId || `#${(args.pageIndex ?? 0) + 1}`}`;
    case 'select_page': return `切换当前页到 ${args.pageId || `#${(args.pageIndex ?? 0) + 1}`}`;
    case 'set_page_approved': return `${args.approved ? '标记' : '取消'}页面已核对`;
    case 'render_page_preview': return '渲染页面预览图';
    case 'export_bcs_script': return `导出 BCS v${args.version || 3} 字幕脚本`;
    case 'import_bcs_script': return '导入并应用 BCS 字幕脚本';
    case 'list_bubbles': return '查询气泡列表';
    case 'add_bubble': return `新增气泡「${String(args.text || '').slice(0, 18)}」`;
    case 'update_bubble': return `修改气泡 ${args.bubbleId || `#${(args.bubbleIndex ?? 0) + 1}`}`;
    case 'batch_update_bubbles': return '批量修改气泡样式';
    case 'delete_bubble': return `删除气泡 ${args.bubbleId || `#${(args.bubbleIndex ?? 0) + 1}`}`;
    case 'duplicate_bubble': return `复制气泡 ${args.bubbleId || `#${(args.bubbleIndex ?? 0) + 1}`}`;
    case 'reorder_bubbles': return '调整气泡图层顺序';
    case 'auto_relayout': return args.allPages ? '全工程自动排版' : '单页自动排版';
    case 'list_stickers': return '查询页面贴图列表';
    case 'add_sticker_from_file': return `添加贴图 ${path.basename(String(args.filePath || ''))}`;
    case 'update_sticker': return `修改贴图 ${args.stickerId || ''}`;
    case 'delete_sticker': return `删除贴图 ${args.stickerId || ''}`;
    case 'list_custom_bubbles': return '查询自定义气泡库';
    case 'import_custom_bubble_image': return `导入并处理自定义气泡「${args.name || ''}」`;
    case 'update_custom_bubble': return `微调自定义气泡 ${args.name || args.styleId || ''}`.trim();
    case 'preview_custom_bubble': return `渲染自定义气泡预览 ${args.styleId || ''}`.trim();
    case 'create_custom_bubble_from_recipe': return `通过气泡框编辑器创建「${args.name || ''}」`;
    case 'get_ai_bubble_policy': return '读取 AI 允许生成的气泡白名单与使用说明';
    case 'set_ai_bubble_policy': return '更新 AI 允许生成的气泡白名单';
    case 'import_custom_bubble_pack': return `导入自定义气泡分享包（${path.basename(String(args.filePath || ''))}）`;
    case 'export_custom_bubble_pack': return `导出自定义气泡分享包到 ${path.basename(String(args.outputPath || ''))}`;
    case 'delete_custom_bubble': return `删除自定义气泡 ${args.styleId || ''}`;
    case 'list_custom_tails': return '查询自定义尾巴库';
    case 'create_custom_tail': return `创建/编辑自定义尾巴「${args.name || ''}」`;
    case 'import_custom_tail_image': return `导入图片尾巴「${args.name || ''}」`;
    case 'update_custom_tail': return `修改自定义尾巴 ${args.tailStyleId || ''}`;
    case 'preview_custom_tail': return `预览自定义尾巴 ${args.tailStyleId || ''}`;
    case 'import_custom_tail_pack': return `导入自定义尾巴分享包（${path.basename(String(args.filePath || ''))}）`;
    case 'export_custom_tail_pack': return `导出自定义尾巴分享包到 ${path.basename(String(args.outputPath || ''))}`;
    case 'delete_custom_tail': return `删除自定义尾巴 ${args.tailStyleId || ''}`;
    case 'undo': return `撤销操作 ×${args.steps || 1}`;
    case 'redo': return `重做操作 ×${args.steps || 1}`;
    case 'export_rendered_pages': return `批量导出成图到 ${args.outputDir || ''}`;
    case 'get_agent_activity_log': return '查询 AI 操作记录日志';
    default: return `执行工具 ${tool}`;
  }
}

function guessMimeType(filePath) {
  const ext = path.extname(String(filePath || '')).toLowerCase();
  switch (ext) {
    case '.png': return 'image/png';
    case '.webp': return 'image/webp';
    case '.jpg':
    case '.jpeg': return 'image/jpeg';
    case '.gif': return 'image/gif';
    case '.bmp': return 'image/bmp';
    default: return 'image/png';
  }
}

function createMcpBridge({
  userDataDir,
  appVersion,
  sourceDir,
  dispatchToRenderer,
  waitForRendererReady,
  onActivityUpdate,
  onStatusUpdate,
  readSettings,
  saveSettings,
  authorizeExportDirectory,
}) {
  let server = null;
  let running = false;
  let enabled = true;
  let port = DEFAULT_MCP_PORT;
  let lastError = '';
  let activities = [];
  let activitiesLoaded = false;
  let activitiesLoadPromise = null;
  let lifecycleQueue = Promise.resolve();
  const mcpDir = path.join(userDataDir, 'mcp');
  const stdioScriptPath = path.join(mcpDir, 'server.js');
  const bridgeMetaPath = path.join(mcpDir, 'bridge.json');
  const toolsMetaPath = path.join(mcpDir, 'tools.json');
  const activityLogPath = path.join(userDataDir, 'agent-activity.json');
  const pendingCommands = new Map();
  let commandSeq = 0;

  function enqueueLifecycle(task) {
    const run = lifecycleQueue.then(task, task);
    lifecycleQueue = run.then(() => {}, () => {});
    return run;
  }

  async function loadActivities() {
    if (activitiesLoaded) return activities;
    if (activitiesLoadPromise) return activitiesLoadPromise;
    activitiesLoadPromise = (async () => {
      try {
        const raw = await fs.readFile(activityLogPath, 'utf8');
        const parsed = JSON.parse(raw);
        const loaded = Array.isArray(parsed)
          ? parsed
          : (parsed && Array.isArray(parsed.entries) ? parsed.entries : []);
        if (activities.length === 0) {
          activities = loaded.slice(0, MAX_ACTIVITY_ENTRIES);
        } else {
          const seen = new Set(activities.map((e) => e?.id).filter(Boolean));
          for (const item of loaded) {
            if (activities.length >= MAX_ACTIVITY_ENTRIES) break;
            if (!item?.id || !seen.has(item.id)) activities.push(item);
          }
        }
      } catch {
        // Fresh installation or unreadable log; preserve any in-memory entries.
      }
      activitiesLoaded = true;
      return activities;
    })().finally(() => {
      activitiesLoadPromise = null;
    });
    return activitiesLoadPromise;
  }

  let activityPersistSeq = 0;
  let activityPersistTimer = null;
  let activityPersistInFlight = null;
  let activityPersistDirty = false;

  async function retryRenameWin(src, dst, attempts = 5) {
    let delayMs = 20;
    for (let i = 0; i < attempts; i++) {
      try {
        await fs.rename(src, dst);
        return;
      } catch (error) {
        const retryable = error && (error.code === 'EPERM' || error.code === 'EBUSY' || error.code === 'EACCES');
        if (!retryable || i === attempts - 1) throw error;
        await new Promise((resolve) => setTimeout(resolve, delayMs));
        delayMs = Math.min(200, delayMs * 2);
      }
    }
  }

  async function persistActivitiesNow() {
    activityPersistSeq = (activityPersistSeq + 1) % 1000000;
    const payload = JSON.stringify({
      format: 'langbai-agent-activity-log',
      schemaVersion: 1,
      updatedAt: new Date().toISOString(),
      entries: activities,
    });
    const tmp = `${activityLogPath}.tmp-${process.pid}-${Date.now()}-${activityPersistSeq}`;
    await fs.mkdir(path.dirname(activityLogPath), { recursive: true });
    await fs.writeFile(tmp, payload, 'utf8');
    try {
      await retryRenameWin(tmp, activityLogPath);
    } catch (error) {
      await fs.rm(tmp, { force: true }).catch(() => {});
      throw error;
    }
  }

  async function flushPendingActivities() {
    if (activityPersistTimer) {
      clearTimeout(activityPersistTimer);
      activityPersistTimer = null;
    }
    while (activityPersistDirty || activityPersistInFlight) {
      if (activityPersistInFlight) {
        await activityPersistInFlight.catch(() => {});
        continue;
      }
      activityPersistDirty = false;
      activityPersistInFlight = persistActivitiesNow()
        .catch(() => {})
        .finally(() => { activityPersistInFlight = null; });
      await activityPersistInFlight;
    }
  }

  function schedulePersistActivities() {
    activityPersistDirty = true;
    if (activityPersistTimer) return;
    activityPersistTimer = setTimeout(() => {
      activityPersistTimer = null;
      void flushPendingActivities();
    }, 150);
    if (typeof activityPersistTimer.unref === 'function') {
      activityPersistTimer.unref();
    }
  }

  async function appendActivity(entry) {
    await loadActivities();
    activities.unshift(entry);
    if (activities.length > MAX_ACTIVITY_ENTRIES) {
      activities.length = MAX_ACTIVITY_ENTRIES;
    }
    schedulePersistActivities();
    if (typeof onActivityUpdate === 'function') {
      try {
        onActivityUpdate(entry);
      } catch {
        // Ignore renderer teardown errors.
      }
    }
  }

  async function clearActivities() {
    activities = [];
    activitiesLoaded = true;
    activityPersistDirty = true;
    await flushPendingActivities();
    if (typeof onActivityUpdate === 'function') {
      try {
        onActivityUpdate({ type: 'cleared' });
      } catch {
        // Ignore.
      }
    }
    return [];
  }

  async function deployStdioFiles() {
    await fs.mkdir(mcpDir, { recursive: true });
    const bundledServerPath = path.join(sourceDir, 'mcp-server.js');
    try {
      const content = await fs.readFile(bundledServerPath, 'utf8');
      await fs.writeFile(stdioScriptPath, content, 'utf8');
    } catch (error) {
      lastError = `无法部署 MCP stdio 脚本：${error.message}`;
    }
    await fs.writeFile(
      toolsMetaPath,
      JSON.stringify({
        serverName: 'langbai-manga-caption-studio',
        serverVersion: appVersion,
        tools: MCP_TOOLS,
        resources: MCP_RESOURCES,
      }, null, 2),
      'utf8',
    );
    const specCandidates = [
      path.join(sourceDir, 'assets', 'custom-bubble-spec.md'),
      path.join(sourceDir, '..', '自定义气泡样式导入规范.md'),
      path.join(sourceDir, '自定义气泡样式导入规范.md'),
    ];
    for (const candidate of specCandidates) {
      try {
        const specText = await fs.readFile(candidate, 'utf8');
        await fs.writeFile(path.join(mcpDir, 'custom-bubble-spec.md'), specText, 'utf8');
        break;
      } catch {
        // Try next candidate.
      }
    }
    await writeBridgeMeta();
  }

  async function writeBridgeMeta() {
    await fs.mkdir(mcpDir, { recursive: true });
    const meta = {
      enabled,
      running,
      host: '127.0.0.1',
      port,
      url: `http://127.0.0.1:${port}/mcp`,
      healthUrl: `http://127.0.0.1:${port}/health`,
      stdioScriptPath,
      userDataDir,
      appVersion,
      pid: process.pid,
      updatedAt: new Date().toISOString(),
    };
    await fs.writeFile(bridgeMetaPath, JSON.stringify(meta, null, 2), 'utf8');
  }

  function getStatus() {
    const escapedPath = stdioScriptPath.replace(/\\/g, '\\\\');
    const stdioConfigSnippet = JSON.stringify({
      mcpServers: {
        'langbai-manga-caption-studio': {
          command: 'node',
          args: [stdioScriptPath],
        },
      },
    }, null, 2);
    const httpConfigSnippet = JSON.stringify({
      mcpServers: {
        'langbai-manga-caption-studio': {
          url: `http://127.0.0.1:${port}/mcp`,
        },
      },
    }, null, 2);
    return {
      enabled,
      running,
      host: '127.0.0.1',
      port,
      url: `http://127.0.0.1:${port}/mcp`,
      stdioScriptPath,
      stdioScriptEscaped: escapedPath,
      bridgeMetaPath,
      activityLogPath,
      toolCount: MCP_TOOLS.length,
      activityCount: activities.length,
      lastError,
      stdioConfigSnippet,
      httpConfigSnippet,
    };
  }

  function resolveRendererCommand(id, payload) {
    const pending = pendingCommands.get(id);
    if (!pending) return false;
    pendingCommands.delete(id);
    clearTimeout(pending.timer);
    if (payload && payload.ok) {
      pending.resolve(payload.data);
    } else {
      pending.reject(new Error(payload?.error || '渲染进程执行 MCP 指令失败'));
    }
    return true;
  }

  async function sendCommandToRenderer(tool, payload, activityId = null) {
    if (typeof waitForRendererReady === 'function') {
      const ready = await waitForRendererReady(15000);
      if (!ready) {
        throw new Error('软件主窗口尚未完成初始化，请稍候重试。');
      }
    }
    return new Promise((resolve, reject) => {
      const id = `cmd-${Date.now()}-${++commandSeq}`;
      const deadlineMs = Date.now() + COMMAND_TIMEOUT_MS;
      const timer = setTimeout(() => {
        pendingCommands.delete(id);
        reject(new Error(`执行 ${tool} 超时（超过 ${COMMAND_TIMEOUT_MS / 1000} 秒），请确认软件窗口已打开并处于就绪状态。`));
      }, COMMAND_TIMEOUT_MS);
      pendingCommands.set(id, { resolve, reject, timer });
      try {
        const sent = dispatchToRenderer({ id, activityId, tool, args: payload, deadlineMs });
        if (!sent) {
          pendingCommands.delete(id);
          clearTimeout(timer);
          reject(new Error('软件主窗口尚未就绪，请等待界面加载完成后重试。'));
        }
      } catch (error) {
        pendingCommands.delete(id);
        clearTimeout(timer);
        reject(error);
      }
    });
  }

  function requireAbsolutePath(input, label) {
    const raw = String(input || '').trim();
    if (!raw || !path.isAbsolute(raw)) {
      throw new Error(`${label}必须是绝对路径：${input}`);
    }
    return path.resolve(raw);
  }

  async function readBinaryFileChecked(filePath, maxBytes, label) {
    const resolved = requireAbsolutePath(filePath, label);
    const stat = await fs.stat(resolved);
    if (!stat.isFile()) throw new Error(`${label}不是有效文件：${resolved}`);
    if (stat.size <= 0) throw new Error(`${label}为空文件：${resolved}`);
    if (stat.size > maxBytes) {
      throw new Error(`${label}体积过大（${(stat.size / (1024 * 1024)).toFixed(1)} MB）：${resolved}`);
    }
    const bytes = await fs.readFile(resolved);
    return {
      path: resolved,
      name: path.basename(resolved),
      mime: guessMimeType(resolved),
      base64: bytes.toString('base64'),
      sizeBytes: bytes.length,
    };
  }

  async function prepareToolPayload(tool, rawArgs) {
    const args = rawArgs && typeof rawArgs === 'object' ? { ...rawArgs } : {};
    if (tool === 'import_images' || tool === 'insert_images') {
      const filePaths = Array.isArray(args.filePaths) ? args.filePaths : [];
      if (filePaths.length === 0) throw new Error('filePaths 不能为空');
      const files = [];
      for (const fp of filePaths) {
        files.push(await readBinaryFileChecked(fp, MAX_IMPORT_IMAGE_BYTES, '图片文件'));
      }
      args.files = files;
    } else if (
      tool === 'replace_page_image'
      || tool === 'add_sticker_from_file'
      || tool === 'import_custom_bubble_image'
      || tool === 'import_custom_tail_image'
    ) {
      if (!args.filePath) throw new Error('缺少必填参数 filePath');
      args.file = await readBinaryFileChecked(args.filePath, MAX_IMPORT_IMAGE_BYTES, '图片文件');
    } else if (tool === 'import_custom_bubble_pack' || tool === 'import_custom_tail_pack') {
      if (!args.filePath) throw new Error('缺少必填参数 filePath');
      const resolved = requireAbsolutePath(args.filePath, '分享包文件');
      const stat = await fs.stat(resolved);
      if (stat.size > MAX_IMPORT_IMAGE_BYTES) throw new Error('分享包文件过大');
      args.packJson = await fs.readFile(resolved, 'utf8');
      args.fileName = path.basename(resolved);
    } else if (tool === 'import_bcs_script') {
      if ((!args.script || !String(args.script).trim()) && args.filePath) {
        const resolved = requireAbsolutePath(args.filePath, '字幕脚本文件');
        const stat = await fs.stat(resolved);
        if (stat.size > MAX_IMPORT_SCRIPT_BYTES) throw new Error('字幕脚本文件过大');
        const rawText = await fs.readFile(resolved, 'utf8');
        args.script = rawText.startsWith('\ufeff') ? rawText.slice(1) : rawText;
      }
      if (!args.script || !String(args.script).trim()) {
        throw new Error('请提供 script 文本或有效的 filePath');
      }
    } else if (tool === 'export_rendered_pages') {
      args.outputDir = requireAbsolutePath(args.outputDir, 'outputDir');
      if (typeof authorizeExportDirectory === 'function') {
        authorizeExportDirectory(args.outputDir);
      }
    } else if (
      (tool === 'export_bcs_script'
        || tool === 'export_custom_bubble_pack'
        || tool === 'export_custom_tail_pack'
        || tool === 'render_page_preview'
        || tool === 'preview_custom_bubble'
        || tool === 'preview_custom_tail')
      && args.outputPath !== undefined
      && args.outputPath !== null
      && String(args.outputPath).trim() !== ''
    ) {
      args.outputPath = requireAbsolutePath(args.outputPath, 'outputPath');
    }
    return args;
  }

  async function finalizeToolResult(tool, rawArgs, result) {
    if (!result || typeof result !== 'object') return result;
    if (tool === 'export_bcs_script' && rawArgs?.outputPath && typeof result.script === 'string') {
      const target = requireAbsolutePath(rawArgs.outputPath, 'outputPath');
      await fs.mkdir(path.dirname(target), { recursive: true });
      await fs.writeFile(target, result.script, 'utf8');
      result.savedPath = target;
    } else if (
      (tool === 'export_custom_bubble_pack' || tool === 'export_custom_tail_pack')
      && rawArgs?.outputPath
      && typeof result.packJson === 'string'
    ) {
      const target = requireAbsolutePath(rawArgs.outputPath, 'outputPath');
      await fs.mkdir(path.dirname(target), { recursive: true });
      await fs.writeFile(target, result.packJson, 'utf8');
      result.savedPath = target;
      delete result.packJson;
    } else if (
      (tool === 'render_page_preview' ||
        tool === 'preview_custom_bubble' ||
        tool === 'preview_custom_tail')
      && rawArgs?.outputPath
      && typeof result.pngBase64 === 'string'
    ) {
      const target = requireAbsolutePath(rawArgs.outputPath, 'outputPath');
      await fs.mkdir(path.dirname(target), { recursive: true });
      await fs.writeFile(target, Buffer.from(result.pngBase64, 'base64'));
      result.savedPath = target;
    } else if (tool === 'export_rendered_pages' && result.alreadyWritten === true) {
      const outDir = requireAbsolutePath(rawArgs?.outputDir, 'outputDir');
      const rendered = Array.isArray(result.renderedFiles) ? result.renderedFiles : [];
      result.outputDir = outDir;
      result.files = Array.isArray(result.files)
        ? result.files
        : rendered.map((item) => ({
            pageIndex: item.pageIndex,
            pageId: item.pageId,
            fileName: item.fileName,
            path: path.join(outDir, path.basename(String(item.fileName || 'page.png'))),
            sizeBytes: item.sizeBytes,
          }));
      result.exportedCount = result.files.length;
      delete result.alreadyWritten;
      delete result.renderedFiles;
    } else if (tool === 'export_rendered_pages' && Array.isArray(result.renderedFiles)) {
      const outDir = requireAbsolutePath(rawArgs?.outputDir, 'outputDir');
      await fs.mkdir(outDir, { recursive: true });
      const overwrite = rawArgs?.overwrite !== false;
      const written = [];
      const resolvedRoot = path.resolve(outDir);
      const rootPrefix = resolvedRoot.endsWith(path.sep) ? resolvedRoot : `${resolvedRoot}${path.sep}`;
      for (const item of result.renderedFiles) {
        let safeName = path.basename(String(item.fileName || 'page.png'))
          .replace(/[\x00-\x1f<>:"/\\|?*]/g, '_')
          .replace(/[. ]+$/g, '');
        if (!safeName || safeName === '.' || safeName === '..' || /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\s*\.|$)/i.test(safeName)) {
          safeName = `page_${written.length + 1}.png`;
        }
        const target = path.resolve(resolvedRoot, safeName);
        if (!target.startsWith(rootPrefix)) {
          throw new Error(`非法导出文件名：${item.fileName}`);
        }
        const bytes = Buffer.from(item.pngBase64, 'base64');
        if (!overwrite) {
          await fs.writeFile(target, bytes, { flag: 'wx' });
        } else {
          await fs.writeFile(target, bytes);
        }
        written.push({
          fileName: safeName,
          path: target,
          sizeBytes: bytes.length,
          pageIndex: item.pageIndex,
          pageId: item.pageId,
        });
      }
      result.outputDir = outDir;
      result.exportedCount = written.length;
      result.files = written;
      delete result.renderedFiles;
    }
    return result;
  }

  async function executeTool(tool, rawArgs, clientName = 'external-agent') {
    const start = Date.now();
    const args = rawArgs && typeof rawArgs === 'object' ? rawArgs : {};
    const toolDef = MCP_TOOLS.find((t) => t.name === tool);
    if (!toolDef) {
      throw new Error(`未知 MCP 工具：${tool}`);
    }

    const activityId = tool === 'get_agent_activity_log'
      ? null
      : `act-${Date.now()}-${crypto.randomBytes(3).toString('hex')}`;
    let result;
    let errorMessage = null;
    try {
      if (tool === 'get_agent_activity_log') {
        await loadActivities();
        const limit = Math.max(1, Math.min(MAX_ACTIVITY_ENTRIES, Number(args.limit || 50)));
        const onlyMutations = args.onlyMutations === true;
        const filterTool = args.tool ? String(args.tool) : null;
        const filtered = activities
          .filter((entry) => (!onlyMutations || entry.isMutation) && (!filterTool || entry.tool === filterTool))
          .slice(0, limit);
        result = {
          total: activities.length,
          returned: filtered.length,
          entries: filtered,
          summary: `返回 ${filtered.length} 条 AI 操作记录`,
        };
      } else {
        const prepared = await prepareToolPayload(tool, args);
        result = await sendCommandToRenderer(tool, prepared, activityId);
        result = await finalizeToolResult(tool, args, result);
      }
    } catch (error) {
      errorMessage = String(error?.message || error);
      throw error;
    } finally {
      if (tool !== 'get_agent_activity_log') {
        const entry = {
          id: activityId || `act-${Date.now()}-${crypto.randomBytes(3).toString('hex')}`,
          timestamp: new Date().toISOString(),
          client: String(clientName || 'external-agent'),
          tool,
          category: TOOL_CATEGORIES[tool] || 'other',
          isMutation: MUTATING_TOOLS.has(tool),
          summary: summarizeToolAction(tool, args, errorMessage ? null : result),
          projectId: result?.projectId || args.projectId || null,
          projectName: result?.projectName
            || (['create_project', 'open_project', 'rename_project'].includes(tool)
              ? args.name || null
              : null),
          args: sanitizeForLog(args),
          status: errorMessage ? 'error' : 'ok',
          durationMs: Date.now() - start,
          resultSummary: errorMessage
            ? null
            : (typeof result?.summary === 'string' ? result.summary : null),
          error: errorMessage,
        };
        await appendActivity(entry);
      }
    }
    return result;
  }

  async function readResource(uri) {
    if (uri === 'langbai://custom-bubble-spec') {
      const candidates = [
        path.join(sourceDir, 'assets', 'custom-bubble-spec.md'),
        path.join(sourceDir, '..', '自定义气泡样式导入规范.md'),
        path.join(sourceDir, '自定义气泡样式导入规范.md'),
        path.join(mcpDir, 'custom-bubble-spec.md'),
      ];
      for (const candidate of candidates) {
        try {
          const text = await fs.readFile(candidate, 'utf8');
          return { uri, mimeType: 'text/markdown', text };
        } catch {
          // Try next.
        }
      }
      return {
        uri,
        mimeType: 'text/markdown',
        text: '# 自定义气泡样式导入规范\n\n支持导入透明背景 PNG/WebP（九宫格 nineSlice 或 stretch），或导入标准 `langbai-custom-bubble-pack` JSON 分享包（`.bcs-bubble.json` / `.bcs-bubbles.json`）。',
      };
    }
    if (uri === 'langbai://activity-log') {
      await loadActivities();
      return {
        uri,
        mimeType: 'application/json',
        text: JSON.stringify(activities, null, 2),
      };
    }
    throw new Error(`未知资源 URI：${uri}`);
  }

  async function handleJsonRpcMessage(message, clientName) {
    if (!message || typeof message !== 'object' || message.jsonrpc !== '2.0') {
      return {
        jsonrpc: '2.0',
        id: message?.id ?? null,
        error: { code: -32600, message: 'Invalid JSON-RPC 2.0 request' },
      };
    }
    const { id, method, params } = message;
    if (method === 'notifications/initialized' || method === 'notifications/cancelled') {
      return null;
    }
    if (method === 'initialize') {
      const requestedVersion = params?.protocolVersion;
      const protocolVersion = typeof requestedVersion === 'string' && requestedVersion
        ? requestedVersion
        : '2025-03-26';
      return {
        jsonrpc: '2.0',
        id,
        result: {
          protocolVersion,
          capabilities: {
            tools: { listChanged: false },
            resources: { listChanged: false },
          },
          serverInfo: {
            name: 'langbai-manga-caption-studio',
            version: appVersion,
          },
          instructions:
            '你正在通过官方 MCP 协议直接操控「浪白漫画字幕工坊」桌面端。'
            + '你可以列出/新建/打开/保存工程、导入/插入/替换/重排/删除漫画图片、导出/导入 BCS v3 字幕脚本、'
            + '增删改查任意气泡（含 360° 自由尾尖/弯度/尾根粗细、内置与自定义塑形/符号串/图片尾巴、自定义气泡样式）、'
            + '将任意原始气泡图片通过自动抠底/裁边/探测安全区与视觉预览处理成完全可用的自定义气泡框、操作贴图、管理分享包、'
            + '渲染页面预览图进行视觉检查，以及批量导出高清成图。所有修改均自动进入撤销栈并记入 AI 操作审计日志。',
        },
      };
    }
    if (method === 'ping') {
      return { jsonrpc: '2.0', id, result: {} };
    }
    if (method === 'tools/list') {
      return {
        jsonrpc: '2.0',
        id,
        result: { tools: MCP_TOOLS },
      };
    }
    if (method === 'resources/list') {
      return {
        jsonrpc: '2.0',
        id,
        result: { resources: MCP_RESOURCES },
      };
    }
    if (method === 'resources/read') {
      try {
        const content = await readResource(params?.uri);
        return {
          jsonrpc: '2.0',
          id,
          result: { contents: [content] },
        };
      } catch (error) {
        return {
          jsonrpc: '2.0',
          id,
          error: { code: -32002, message: String(error.message || error) },
        };
      }
    }
    if (method === 'tools/call') {
      const toolName = String(params?.name || '');
      const toolArgs = params?.arguments && typeof params.arguments === 'object'
        ? params.arguments
        : {};
      try {
        const result = await executeTool(toolName, toolArgs, clientName);
        const content = [];
        const returnImage = (toolName === 'render_page_preview'
          || toolName === 'preview_custom_bubble'
          || toolName === 'preview_custom_tail')
          && toolArgs.returnImage !== false;
        let textPayload = result;
        if (returnImage && result && typeof result.pngBase64 === 'string') {
          const { pngBase64, ...meta } = result;
          textPayload = meta;
          content.push({
            type: 'text',
            text: JSON.stringify(textPayload, null, 2),
          });
          content.push({
            type: 'image',
            data: pngBase64,
            mimeType: 'image/png',
          });
        } else {
          if (result && typeof result.pngBase64 === 'string' && !returnImage) {
            const { pngBase64: _omit, ...meta } = result;
            textPayload = meta;
          }
          content.push({
            type: 'text',
            text: JSON.stringify(textPayload, null, 2),
          });
        }
        return {
          jsonrpc: '2.0',
          id,
          result: {
            content,
            isError: false,
          },
        };
      } catch (error) {
        return {
          jsonrpc: '2.0',
          id,
          result: {
            content: [{ type: 'text', text: `错误：${error.message || error}` }],
            isError: true,
          },
        };
      }
    }
    return {
      jsonrpc: '2.0',
      id: id ?? null,
      error: { code: -32601, message: `Method not found: ${method}` },
    };
  }

  function readRequestBody(req) {
    return new Promise((resolve, reject) => {
      const chunks = [];
      let total = 0;
      let settled = false;
      const finish = (err, val) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        if (err) reject(err);
        else resolve(val);
      };
      const timer = setTimeout(() => {
        const err = new Error('Request body timeout');
        err.statusCode = 408;
        req.pause();
        finish(err);
      }, 30000);
      req.on('data', (chunk) => {
        if (settled) return;
        total += chunk.length;
        if (total > MAX_REQUEST_BODY_BYTES) {
          const err = new Error('Request payload too large');
          err.statusCode = 413;
          req.pause();
          finish(err);
          return;
        }
        chunks.push(chunk);
      });
      req.on('end', () => finish(null, Buffer.concat(chunks).toString('utf8')));
      req.on('aborted', () => finish(new Error('Request aborted')));
      req.on('close', () => {
        if (!req.complete) finish(new Error('Request closed prematurely'));
      });
      req.on('error', (err) => finish(err));
    });
  }

  function sendJson(res, statusCode, payload) {
    const body = Buffer.from(JSON.stringify(payload), 'utf8');
    res.writeHead(statusCode, {
      'Content-Type': 'application/json; charset=utf-8',
      'Content-Length': body.length,
      'Cache-Control': 'no-store',
    });
    res.end(body);
  }

  function isAllowedLoopbackHost(hostHeader) {
    if (!hostHeader) return true;
    const host = String(hostHeader).trim().toLowerCase();
    return host === `127.0.0.1:${port}`
      || host === `localhost:${port}`
      || host === `[::1]:${port}`
      || host === '127.0.0.1'
      || host === 'localhost'
      || host === '[::1]';
  }

  function rejectAllPending(reason = 'MCP 服务已停止，挂起指令已取消') {
    for (const [id, pending] of pendingCommands.entries()) {
      clearTimeout(pending.timer);
      pendingCommands.delete(id);
      pending.reject(new Error(reason));
    }
  }

  async function handleHttpRequest(req, res) {
    try {
      if (!isAllowedLoopbackHost(req.headers.host)) {
        return sendJson(res, 403, { error: 'Forbidden host' });
      }
      const origin = req.headers.origin;
      if (origin && String(origin).trim() !== '') {
        return sendJson(res, 403, { error: 'Cross-origin MCP requests are blocked' });
      }

      const urlObj = new URL(req.url || '/', `http://127.0.0.1:${port}`);
      const clientName = String(req.headers['x-mcp-client'] || 'http-agent');

      if (req.method === 'GET' && urlObj.pathname === '/health') {
        return sendJson(res, 200, {
          ok: true,
          service: 'langbai-manga-caption-studio-mcp',
          version: appVersion,
          port,
          toolCount: MCP_TOOLS.length,
        });
      }

      if (req.method === 'GET' && urlObj.pathname === '/api/activity') {
        await loadActivities();
        return sendJson(res, 200, { entries: activities });
      }

      if (req.method === 'GET' && urlObj.pathname === '/mcp') {
        return sendJson(res, 200, {
          name: 'langbai-manga-caption-studio',
          version: appVersion,
          transport: 'streamable-http',
          endpoint: `http://127.0.0.1:${port}/mcp`,
          toolCount: MCP_TOOLS.length,
        });
      }

      if (req.method === 'POST' && urlObj.pathname === '/mcp') {
        const contentType = String(req.headers['content-type'] || '').toLowerCase();
        if (!contentType.includes('application/json')) {
          return sendJson(res, 415, {
            jsonrpc: '2.0',
            id: null,
            error: {
              code: -32600,
              message: 'Unsupported Media Type: Content-Type must be application/json',
            },
          });
        }
        let raw;
        try {
          raw = await readRequestBody(req);
        } catch (error) {
          const status = error?.statusCode === 413 ? 413 : error?.statusCode === 408 ? 408 : 400;
          res.setHeader('Connection', 'close');
          return sendJson(res, status, {
            jsonrpc: '2.0',
            id: null,
            error: { code: -32600, message: String(error?.message || error) },
          });
        }
        let parsed;
        try {
          parsed = JSON.parse(raw);
        } catch (error) {
          return sendJson(res, 400, {
            jsonrpc: '2.0',
            id: null,
            error: { code: -32700, message: `Parse error: ${error.message || error}` },
          });
        }
        if (Array.isArray(parsed)) {
          if (parsed.length === 0) {
            return sendJson(res, 400, {
              jsonrpc: '2.0',
              id: null,
              error: { code: -32600, message: 'Invalid Request: empty batch' },
            });
          }
          const replies = [];
          for (const item of parsed) {
            const reply = await handleJsonRpcMessage(item, clientName);
            if (reply !== null) replies.push(reply);
          }
          if (replies.length === 0) {
            res.writeHead(202);
            res.end();
            return;
          }
          return sendJson(res, 200, replies);
        }
        const reply = await handleJsonRpcMessage(parsed, clientName);
        if (reply === null) {
          res.writeHead(202);
          res.end();
          return;
        }
        return sendJson(res, 200, reply);
      }

      if (req.method === 'DELETE' && urlObj.pathname === '/mcp') {
        res.writeHead(204);
        res.end();
        return;
      }

      sendJson(res, 404, { error: 'Not found' });
    } catch (error) {
      if (!res.headersSent) {
        sendJson(res, 500, { error: String(error?.message || error) });
      } else if (!res.writableEnded) {
        res.end();
      }
    }
  }

  function emitStatusUpdate() {
    if (typeof onStatusUpdate === 'function') {
      try {
        onStatusUpdate(getStatus());
      } catch {
        // Ignore teardown errors.
      }
    }
  }

  async function stopUnlocked({ writeMeta = true } = {}) {
    rejectAllPending('MCP 服务已停止，挂起指令已取消');
    await flushPendingActivities();
    if (server) {
      const closing = server;
      server = null;
      await new Promise((resolve) => {
        closing.close(() => resolve());
        if (typeof closing.closeAllConnections === 'function') {
          closing.closeAllConnections();
        }
      });
    }
    running = false;
    if (writeMeta) {
      await writeBridgeMeta().catch(() => {});
    }
  }

  async function startUnlocked({ desiredEnabled, desiredPort } = {}) {
    await loadActivities();
    const settings = typeof readSettings === 'function' ? await readSettings() : {};
    enabled = desiredEnabled !== undefined ? Boolean(desiredEnabled) : settings.mcpEnabled !== false;
    const rawPort = desiredPort !== undefined ? Number(desiredPort) : Number(settings.mcpPort || DEFAULT_MCP_PORT);
    port = Number.isInteger(rawPort) && rawPort >= 1024 && rawPort <= 65535
      ? rawPort
      : DEFAULT_MCP_PORT;
    lastError = '';

    await stopUnlocked({ writeMeta: false });
    await deployStdioFiles();

    if (!enabled) {
      await writeBridgeMeta();
      emitStatusUpdate();
      return getStatus();
    }

    await new Promise((resolve) => {
      const srv = http.createServer((req, res) => {
        void handleHttpRequest(req, res);
      });
      let settled = false;
      srv.on('error', (error) => {
        running = false;
        lastError = `端口 ${port} 启动失败：${error.message}`;
        if (!settled) {
          settled = true;
          resolve();
        } else {
          if (server === srv) server = null;
          emitStatusUpdate();
        }
      });
      srv.listen(port, '127.0.0.1', () => {
        server = srv;
        running = true;
        lastError = '';
        if (!settled) {
          settled = true;
          resolve();
        }
      });
    });
    await writeBridgeMeta();
    emitStatusUpdate();
    return getStatus();
  }

  function stop(options) {
    return enqueueLifecycle(() => stopUnlocked(options));
  }

  function start(options) {
    return enqueueLifecycle(() => startUnlocked(options));
  }

  function setConfig({ enabled: nextEnabled, port: nextPort }) {
    return enqueueLifecycle(async () => {
      const prevEnabled = enabled;
      const prevPort = port;
      const initialSettings = typeof readSettings === 'function' ? await readSettings() : {};
      const targetEnabled = nextEnabled !== undefined ? Boolean(nextEnabled) : (initialSettings.mcpEnabled !== false);
      const targetPort = nextPort !== undefined ? Number(nextPort) : Number(initialSettings.mcpPort || DEFAULT_MCP_PORT);
      const status = await startUnlocked({ desiredEnabled: targetEnabled, desiredPort: targetPort });
      if (targetEnabled && !status.running) {
        const bindError = status.lastError;
        if (prevEnabled && prevPort !== targetPort) {
          await startUnlocked({ desiredEnabled: prevEnabled, desiredPort: prevPort });
          lastError = bindError;
          emitStatusUpdate();
        }
        return getStatus();
      }
      const latestSettings = typeof readSettings === 'function' ? await readSettings() : initialSettings;
      const merged = {
        ...latestSettings,
        mcpEnabled: enabled,
        mcpPort: port,
      };
      if (typeof saveSettings === 'function') {
        await saveSettings(merged);
      }
      return status;
    });
  }

  async function getActivities({ limit = 200 } = {}) {
    await loadActivities();
    await flushPendingActivities();
    return activities.slice(0, Math.max(1, Math.min(MAX_ACTIVITY_ENTRIES, Number(limit) || 200)));
  }

  return {
    start,
    stop,
    setConfig,
    getStatus,
    getActivities,
    clearActivities,
    resolveRendererCommand,
    rejectAllPending,
    executeTool,
    handleJsonRpcMessage,
    MCP_TOOLS,
    MCP_RESOURCES,
  };
}

module.exports = {
  DEFAULT_MCP_PORT,
  MCP_TOOLS,
  MCP_RESOURCES,
  createMcpBridge,
};
