# 浪白漫画字幕工坊 · 自定义气泡样式导入与分享规范

本文档定义在 **浪白漫画字幕工坊** 中导入自定义气泡素材、制作可分享气泡包（`.bcs-bubble.json` / `.bcs-bubbles.json`）以及在 BCS v3 脚本与 MCP 接口中引用自定义气泡的标准规范。

---

## 一、支持导入的两种方式

1. **导入透明背景图片（快速可视化配置）**
   - 格式：`PNG`（强烈推荐，完整透明通道）或 `WebP`。
   - 尺寸建议：宽度 `400–1200 px`，高度 `240–800 px`；单张文件建议 `≤ 2 MB`（最高支持 `6 MB`）。
   - 素材要求：
     - 背景必须完全透明（Alpha = 0），只保留气泡底色、边框与装饰元素。
     - 气泡边缘尽量贴近画布外缘（四周留白 `≤ 5%`），避免在画布中占框过大导致文字框偏小。
     - 若气泡自带固定方向尖角，请关闭「叠加程序尾巴」，或在制作时做成无尾纯框并开启「允许叠加程序尾巴」（这样可随时切换四向指向、7 种尾巴样式与尾巴长度）。
   - 导入后可在软件内的「可视化配置器」实时拖动 **九宫格拉伸辅助线** 与 **文字安全区域**，保存即生效。

2. **导入分享包（`.bcs-bubble.json` / `.bcs-bubbles.json`）**
   - 用于一键导入他人分享的单款自定义气泡或整套气泡合集包。
   - 分享包为纯文本 UTF-8 JSON，内部已嵌入 Base64 编码的图片、九宫格切片与文字安全区域参数，无需附带额外散图，跨设备开箱即用。
   - **工程便携性**：保存 `.bcs.json` 或本地工程时，所有当前工程用到的自定义气泡都会自动内嵌进工程文件中，发给其他用户打开不会缺图。

---

## 二、缩放模式说明（`scaleMode`）

| 模式 | 取值 | 适用素材 | 说明 |
| --- | --- | --- | --- |
| **九宫格不畸变**（推荐） | `"nineSlice"` | 圆角框、花边框、蕾丝框、聊天气泡、对话框 | 四角像素锁定原样不拉伸，仅中部可平铺/拉伸区域随气泡宽高缩放；无论长句短句，边框厚度和角部花纹都保持清晰。 |
| **整体等比拉伸** | `"stretch"` | 不规则手绘涂鸦、异形爆炸框、全幅纹理背景 | 整张素材随气泡宽高直接缩放，适合四边都有不对称大装饰、不适合切九宫格的素材。 |

### 九宫格参数规范（相对原图宽高比例 `0.05 – 0.45`）

- `sliceLeft` + `sliceRight` 必须 `< 0.90`（确保中间横向可拉伸区 ≥ 10%）
- `sliceTop` + `sliceBottom` 必须 `< 0.90`（确保中间纵向可拉伸区 ≥ 10%）
- 默认推荐值：四边 `0.25`（即左右各锁 25%，上下各锁 25%，中间 50% 拉伸）。

---

## 三、文字安全内边距规范（`textInset*`）

文字安全区域决定自动字号（自动挡）和文字居中的排版边界：

- `textInsetLeft` / `textInsetRight` / `textInsetTop` / `textInsetBottom`：取值范围 `0.02 – 0.42`
- 横向：`textInsetLeft + textInsetRight < 0.88`（确保文字可用宽度 ≥ 12%）
- 纵向：`textInsetTop + textInsetBottom < 0.88`（确保文字可用高度 ≥ 12%）
- 如果气泡顶部有蝴蝶结、皇冠、标签条等装饰，可单独把 `textInsetTop` 调大（如 `0.26`），文字就会自动避开装饰区域。

---

## 四、标准分享包 JSON 结构

### 1. 单款气泡包（`*.bcs-bubble.json`）与多款合集包（`*.bcs-bubbles.json`）

统一使用同一套外层包络结构（单款时 `styles` 数组包含 1 项，合集包含多项）：

```json
{
  "format": "langbai-custom-bubble-pack",
  "schemaVersion": 1,
  "exportedAt": "2026-01-01T00:00:00.000Z",
  "packName": "少女漫柔边气泡包",
  "author": "浪白",
  "styles": [
    {
      "id": "cb_shojo_lace_01",
      "name": "蕾丝柔边气泡",
      "category": "少女漫",
      "author": "浪白",
      "description": "适合甜蜜日常与心动台词，支持叠加程序尾巴",
      "imageMime": "image/png",
      "imageBase64": "<透明背景 PNG/WebP 的 Base64 字符串>",
      "imageWidth": 640,
      "imageHeight": 360,
      "scaleMode": "nineSlice",
      "sliceLeft": 0.25,
      "sliceRight": 0.25,
      "sliceTop": 0.25,
      "sliceBottom": 0.25,
      "textInsetLeft": 0.14,
      "textInsetRight": 0.14,
      "textInsetTop": 0.18,
      "textInsetBottom": 0.18,
      "supportsTail": true,
      "recommendedFontColor": "#2A1F2D",
      "recommendedFontFamily": "思源黑体"
    }
  ]
}
```

### 字段说明

| 字段 | 必填 | 类型 | 说明 |
| --- | --- | --- | --- |
| `format` | 是 | string | 固定为 `"langbai-custom-bubble-pack"` |
| `schemaVersion` | 是 | int | 当前为 `1` |
| `packName` | 否 | string | 分享包标题（用于展示与导出命名） |
| `author` | 否 | string | 作者名 / 署名 |
| `styles[].id` | 是 | string | 全局唯一 ID（建议使用字母、数字、下划线或短横线，同 ID 再次导入会更新覆盖） |
| `styles[].name` | 是 | string | 气泡样式显示名称 |
| `styles[].category` | 否 | string | 分类标签（如 `少女漫`、`热血`、`科技感`、`旁白`） |
| `styles[].imageMime` | 否 | string | `"image/png"` 或 `"image/webp"`，默认 `"image/png"` |
| `styles[].imageBase64` | 是 | string | 原始图片字节的 Base64 编码（无 `data:` 前缀也可，带前缀会自动兼容剥离） |
| `styles[].imageWidth` / `imageHeight` | 否 | int | 图片像素尺寸（用于九宫格预览辅助计算） |
| `styles[].scaleMode` | 否 | string | `"nineSlice"`（默认）或 `"stretch"` |
| `styles[].sliceLeft/Right/Top/Bottom` | 否 | number | 九宫格切片比例（`0.05–0.45`） |
| `styles[].textInsetLeft/Right/Top/Bottom` | 否 | number | 文字安全区四边内边距比例（`0.02–0.42`） |
| `styles[].supportsTail` | 否 | bool | 设为 `true` 时，尾巴样式选「默认」会自动附带程序弯尾；设为 `false` 时默认无尾（用户仍可手动开启任意尾巴样式） |
| `styles[].recommendedFontColor` | 否 | string | 建议文字颜色（如 `"#141518"`） |
| `styles[].recommendedFontFamily` | 否 | string | 建议字体名称（如 `"思源黑体"`） |

---

## 五、在 BCS v3 脚本与外部 Agent（MCP）中使用

### BCS v3 脚本示例

```text
@气泡ID=p1-b1
@矩形=120,80,360,180
@气泡=自定义气泡
@自定义气泡ID=cb_shojo_lace_01
@尾巴=右下
@尾巴样式=弯尾
@尾巴长度=1.35
@正文行数=1
今晚月色真美呢。
```

### 外部 Agent（MCP）快捷调用

- `list_custom_bubbles`：查看软件中已安装的自定义气泡列表与 ID
- `import_custom_bubble_image`：直接从本地 PNG/WebP 路径导入并生成自定义气泡
- `import_custom_bubble_pack`：从本地 `.bcs-bubble.json` / `.bcs-bubbles.json` 路径导入分享包
- `export_custom_bubble_pack`：将指定款或全部自定义气泡导出为分享包文件
- `update_bubble` / `add_bubble`：传入 `shape: "custom"`, `customBubbleStyleId: "cb_shojo_lace_01"`, `tailStyle`, `tailLength` 直接应用到页面气泡
