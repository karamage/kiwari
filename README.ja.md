<p align="center"><img src="docs/images/icon.png" width="112" alt="Kiwari（木割）macOS ネイティブ BIM エディタのアイコン"></p>
<h1 align="center">Kiwari</h1>
<p align="center"><b>建物をソースコードとして扱い、人と AI エージェントが一緒に設計する macOS ネイティブ BIM エディタ</b><br>
Swift 6 · Metal 3D · MCP サーバー内蔵 · 外部依存なし · <a href="https://karamage.github.io/kiwari/ja/">公式サイト</a> · <a href="README.md">English</a></p>

![Kiwari の平面図と Metal 3D で AI エージェントの設計提案をレビューしている画面](docs/images/review-ja.png)

変更したいことを書くと、エージェントは**提案**を作ります。プルリクエストと同じ考え方です。追加は緑、変更は橙、削除は赤で平面図と 3D に表示されます。全部を承認しても、一部だけ承認しても、修正を頼んでもかまいません。承認するまで、あなたのモデルは変わりません。

これができるのは、Kiwari の建物がテキストファイルだからです。

```
param ken = 1820 "一間" min=1600 max=2100 step=10

level L1 "1F" elevation=450 height=2600
wall  S  level=L1 from=(0,0) to=(ken*4,0) type=exterior thickness=150
window WN1 in=S at=ken*1.25 width=2560 height=2100 sill=0
room  LDK "LDK" level=L1 at=(ken,ken) use=ldk
```

1 行が 1 要素です。壁の取り合いは自動で処理され、部屋の輪郭と面積は壁から求まり、階段は上の床に穴を開けます。`ken` のスライダーを動かすと、家全体が追従します。`git diff` もそのまま読めます。

名前の由来は「木割」です。柱間をひとつ決めれば各部の寸法が決まる、大工の設計体系から取りました。

## 使ってみる

macOS 14 以降と Swift 6 のツールチェーンが必要です(開発と動作確認は macOS 26・Swift 6.3)。Command Line Tools だけで足り、Xcode は要りません。

```sh
git clone https://github.com/karamage/kiwari.git && cd kiwari
Scripts/bundle.sh && open dist/Kiwari.app
```

右側のエージェントパネルは、お使いの [Claude Code](https://claude.com/claude-code) CLI をあなたのサインインのまま動かします。ほかの MCP クライアントも接続できます。

```sh
claude mcp add kiwari -- "$PWD/dist/Kiwari.app/Contents/Helpers/kiwari" mcp
codex  mcp add kiwari -- "$PWD/dist/Kiwari.app/Contents/Helpers/kiwari" mcp
```

アプリを開いている間、エージェントは表示中のウインドウに接続します。通信は本人だけが開ける Unix ソケットで行います。アプリを使わず `kiwari mcp house.kiwari` でファイルを直接編集することもできます。

## 特徴

**編集方法はひとつ。** 壁のドラッグも、クイックフィックスも、エージェントの操作も、`move E by=(910,0)` のような同じ短いスクリプトになります。どの変更も読めて、取り消せて、誰がしたか分かります。人は青、エージェントは朱です。

**建物のコンパイラ。** 描いている間に 34 種類の検査が走ります。隣の壁まで 40 mm 足りない壁、ソファに当たる扉、窓のない寝室、入れない部屋などを見つけ、多くは修正案も出します。エージェントにも編集のたびに同じ結果が返るので、あなたが見る前に自分で直します。

**見て判断するエージェント。** 平面、断面、3D、室内の画像をエージェントが受け取ります。選択中の要素も伝わるので「*これ*を広げて」で通じます。エージェントが画面上の要素を指し示すこともできます。

**マウスで描いても式が残る。** `(ken*4,0)` と書かれた角に壁をつなぐと、新しい壁にも `(ken*4,0)` と書かれます。

## 図面の中を歩く

<p><img src="docs/images/walk-model.png" width="49%" alt="Kiwari の 3D カットモデル上で歩行の開始位置を選ぶ画面"> <img src="docs/images/walk.png" width="49%" alt="Kiwari のウォークスルーでキッチンの目の高さから庭を見た画面"></p>

キッチンから庭は見えるでしょうか。**歩く**(⌘4)を押すと、平面図から壁が立ち上がります。立ちたい場所を選ぶと、その場の目の高さまで降ります。WASD か矢印キーで歩き、ドラッグで見回します。床や隅の平面図をクリックするとそこまで歩き、Space でおまかせの案内が始まります。扉は近づくと開き、階段で上の階へ行けます。壁や家具は通り抜けられません。歩いている間の編集は、自分のものもエージェントのものもその場に反映されます。

室内の明るさは、指定した日時の太陽と空から計算します。遠くの木立は背景の絵で、敷地の中にあるものだけがモデルです。

## できること

| | |
|---|---|
| **描く** | 壁、扉、窓、柱、梁、床、屋根(陸・片流れ・切妻・寄棟)、階段、手すり、部屋、家具、コメント。吸着、数値入力、階の複製 |
| **見る** | 平面と Metal による 3D、断面、階ごとの切り開き、日時を指定した日射、目の高さでの歩行、レイトレーシングのパース |
| **検査する** | 形状、動線、採光。建築基準法の簡易チェック(任意) |
| **書き出す** | IFC4、DXF、USDZ、GLB、SVG、A3 図面一式の PDF、集計表の CSV、PNG |
| **自動化する** | `kiwari` コマンド: `check` `fix` `fmt` `edit` `diff --render` `render` `export` `mcp` |

<p><img src="docs/images/interior.png" width="49%" alt="Kiwari の Metal ハードウェアレイトレーシングによる室内パース"> <img src="docs/images/section.png" width="49%" alt="Kiwari で生成した2階建て住宅のリアルタイム断面図"></p>

## CI で建物をレビューする

```yaml
- run: kiwari check --strict house.kiwari
- run: kiwari diff main.kiwari house.kiwari --render diff.png
```

`check` は `file:line: severity code: message` 形式で出力し、エラー時に非ゼロ終了します。`--strict` を付けると警告も失敗として扱います。

## 制限

まだ 0.1 です。使う前に次の点を確認してください。

- 建築基準法のチェック(`J…`)は簡易的なものです。問題に早く気づくための目安で、法適合の確認にはなりません。
- IFC と DXF は書き出しだけで、読み込みはまだできません。
- 壁は直線のみです。寄棟屋根は凸形の輪郭に限ります。設備や構造計算の機能はありません。
- 1 つのファイルを同時に編集できる人は 1 人です。エージェントは加われます。複数人では git で共有してください。
- 署名はアドホックなので、当面は自分でビルドしてください。

## ドキュメント

[公式サイト](https://karamage.github.io/kiwari/ja/) · [言語リファレンス](docs/language.md) · [エージェントと MCP](docs/mcp.md) · [設計](docs/architecture.md) · [開発に参加する](CONTRIBUTING.md)(技術ドキュメントは英語)

MIT ライセンスです。
