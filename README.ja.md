# sigtap

sigtap はプログラムの実行を止めずに、実際のメソッド呼び出しを RBS のシグネチャと照合します。

rbs には実行時の型チェッカー [RBS::Test](https://github.com/ruby/rbs/blob/master/docs/sigs.md) が付属しています。
sigtap はそのうち型を判定する部分だけを使い、それ以外の処理を次のように変更しています。

- **型が一致しなくても実行を続けます。**
  RBS::Test はシグネチャに合わない呼び出しを最初に検出した時点で例外を送出します。
  sigtap は不一致を記録し、呼び出し元にそのまま戻り値を返すので、1 回の実行ですべての不一致を確認できます。
- **呼び出し元の情報を変えません。**
  RBS::Test は各メソッドを同名のメソッドでラップするため、コールスタックにフレームが 1 つ増えます。
  sigtap はメソッドに TracePoint を設定するので、呼び出し元を調べるコードからは通常と同じ情報が得られます。
- **同じ不一致は 1 行にまとめます。**
  同じメソッドで同じ条件に違反した呼び出しをまとめ、該当する値の形だけを表示します。
  値そのものは表示しません。
- **同じ形の呼び出しは原則として 1 回だけ検査します。**
  型検査にはメソッドの呼び出し自体よりもはるかに時間がかかるため、メソッドごとに初めて現れた形だけを詳しく検査します。
  呼び出しの形は引数と戻り値のクラスで決まります。
  ただし、Symbol と `true`、`false` は `:asc | :desc` のようにシグネチャに値を列挙することが多いため、値で区別します。
  一度でも不一致が見つかった形は、その後も呼び出しのたびに検査します。
  そのため、報告される件数には実際に一致しなかった呼び出しだけが含まれます。

シグネチャのディレクトリ、検査対象のディレクトリ、ライブラリはプロジェクトの `Steepfile` から読み取ります。
`Steepfile` がない場合も、各シグネチャディレクトリの `manifest.yaml` で `dependencies` に指定した RBS ライブラリを読み込みます。
すでに Steep を使っているプロジェクトでは追加の設定は不要です。

## クイックスタート

```ruby
# Gemfile
gem "sigtap", group: :test, require: false
```

```console
$ bundle exec sigtap run -- bundle exec rake test
...
Shop::Cart#add: argument price expected ::Integer, given Float (1 call)
  at lib/shop/cart.rb:9, called from visit.rb:10
Shop::Cart#total: return expected ::Integer, given Float (1 call)
  at lib/shop/cart.rb:14, called from visit.rb:11
Shop::Pricing.discount: argument code expected ::String, given nil (3 calls)
  at lib/shop/pricing.rb:5, called from visit.rb:14
Shop::Pricing.label: return expected ::String, given nil (1 call)
  at lib/shop/pricing.rb:9, called from visit.rb:16
4 findings: 7 methods of 2 classes watched in 1 process, 13 calls in 9 shapes
```

コマンドはいつもどおりに動き、その終了ステータスが `sigtap run` の終了ステータスになります。
レポートはコマンドの出力のあとに出ます。
ずれ 1 つごとに、コードが違うのか、シグネチャが違うのかを読む人が決めます。
行の終わりの数は、そのずれを起こした呼び出しの回数です。
最後の行は、sigtap が見た呼び出しの数と、その形の数を出します。
形がそのメソッドで初めての呼び出しは全部を検査し、ほかの呼び出しは同じ形のくり返しです。

ずれの下の行は、どこを見ればよいかを示します。
メソッドが定義されている場所と、それを呼んだ行(3 つまで)です。
呼び出し元が検査対象のコード自身のときは、そこへ来るまでの道で、検査対象の外にあるプロジェクトの最初の行を `entered from` で示します。
呼び出しを始めたテストやスクリプトの行です。

```
Chain.weigh: argument parcel expected ::String, given Array[Integer] (2 calls)
  at lib/chain.rb:8, called from lib/chain.rb:6, entered from ship.rb:7, ship.rb:8
```

シグネチャが認めない値は、メソッドがそれを受け取って値を返したときに、ずれになります。
その値を渡した呼び出しがどれも raise で終わったときは、コードがその値を受け取らなかったということです。
たいていは、断ることを確かめるテストです。
そういう値は、別の行で出します。

```
refused: Pick.only: argument order expected :rule, given Symbol (1 call, none returned)
  at lib/pick.rb:11, called from lib/pick.rb:26
```

`--fail` とずれの数は、`refused:` の行を数えません。
値を返した呼び出しが 1 つでもあれば、その行はずれで、返さなかった呼び出しの数が出ます(`(5 calls, 2 did not return)`)。
JSON では、ずれの行に `left`(返さなかった呼び出しの数)があり、断られた値は、ずれと同じキーを持つ `{"refused": ...}` の行になります。

sigtap は、コマンドが起動したすべての Ruby プロセスを見て、それぞれが見たものを足し合わせます。

`sigtap run` に送った TERM は、コマンドに渡します。
sigtap はコマンドが終わるのを待ち、そこまでに見たもののレポートを出して、128 にシグナルの番号を足した値で終わります。
端末からの割り込み(Ctrl-C)は、コマンドにも直接届きます。sigtap は残ってレポートを出します。

## コマンド

- `sigtap run [options] -- COMMAND...` は COMMAND を見ながら動かし、レポートを出します。
  - `--sample POLICY`: `shapes:N` は、呼び出しの形がそのメソッドで初めてのときだけ検査し、同じ形の呼び出しが N 回続いたメソッドから TracePoint を外します。そのあとのずれは見えません。既定は `shapes:10000` です。`shapes` は TracePoint を外しません。1 つのメソッドを何百万回も呼ぶ実行では、その 1 回ごとに時間がかかります([かかる時間](#かかる時間) を見てください)。`all` はすべての呼び出しを検査します。
  - `--skip NAMES`: 触らないクラスとメソッドをカンマで区切って書きます。例: `Shop::Cart,Shop::Cart#add,Shop::Pricing.discount`
  - `--only NAMES`: 見るクラスとメソッドをカンマで区切って書き、シグネチャのほかの部分には触りません。
    変更を確かめる実行では、シグネチャが変わったメソッドだけを見られます。
  - `--narrow`: シグネチャが許しているのに、どの呼び出しも使わなかった型も並べます。下の節を見てください。
  - `--untyped`: シグネチャが `untyped` と書いている場所も、そこで呼び出しが渡した形と一緒に並べます。下の節を見てください。
  - `--ivars`: シグネチャが型を付けたインスタンス変数を、ライブラリのコードが書いていないかも見ます。下の節を見てください。
  - `--fail`: コマンドが成功しても、シグネチャとのずれや計測エラー（JSON の `trouble`）があれば、終了ステータスは 1 になります。
    コマンドが失敗した場合は、その終了ステータスをそのまま返します。
  - `--json`: レポートを JSON Lines で出します。
  - `--methods`: レポートの代わりに、すべてのメソッドを名前で出します。見たメソッドとその呼び出しの数(1 度も呼ばれなければ `never called`)と、見なかったメソッドとその理由です。
    実行が裏付ける型は、実行が呼んだメソッドの型です。
  - `--dir DIR`: 各プロセスが書いたファイルを DIR に残します。
    新しいディレクトリを指定してください。
    `plan.json` または `*.jsonl` がある場合はファイルを残し、コマンドを実行せずに終了ステータス 2 を返します。
- `sigtap report DIR [--json] [--methods]` は、`run --dir` が残したフォルダのレポートを出します。
  シグネチャとのずれや計測エラーがあれば終了ステータスは 1 になります。
  提案だけの場合は 0 です。
- `sigtap diff BASE NEW [--json]` は、NEW にあって BASE にない検出を `new:` で、BASE にあって NEW にない検出を `gone:` で出します。
  それぞれ、`run --dir` が残したフォルダか、`--json` の出力です。
  メソッドと場所と、そこで期待した型が同じなら、同じ検出とみなします。
  新しい検出があれば終了ステータスは 1 になるので、変更がずれを増やしたかをスクリプトで確かめられます。

## 実際の呼び出しよりも広い型を許すシグネチャ

シグネチャは正しくても、広すぎることがあります。
nil が一度も来ない `String?` や、どの呼び出し側も String を渡さない `Integer | String` です。
`--narrow` はそういう場所を、その行の裏づけになる呼び出しの回数と一緒に並べます。

```console
$ bundle exec sigtap run --narrow -- bundle exec rake test
...
narrow: Depot.find: argument id is ::Integer | ::String, no call gave ::String (4 calls) at lib/depot.rb:5
narrow: Depot.find: argument note is ::String?, no call gave ::String (4 calls) at lib/depot.rb:5
narrow: Depot.find: return is ::String?, no call returned nil (4 calls) at lib/depot.rb:5
narrow: Depot.fetch: return is ::String?, no call returned nil (1 call, 1 more did not return) at lib/depot.rb:19
```

1 行が言うのは、この実行の呼び出しがしたことで、コードにできることではありません。
どの呼び出しも通らなかった道が、その型を渡したり返したりするかもしれません。
だから 1 行は証拠で、どうするかは読む人が決めます。
シグネチャを狭めるのか、書かれていないテストがあるのか、です。
これはずれではないので、`--fail` は数えません。
わざと広くした union にも行が出ます。
テストが出力を受け取れるように `IO | StringIO` とした引数は、どのテストも `IO` を渡さないあいだ、行が出ます。

sigtap が見るのは、オーバーロードが 1 つのシグネチャを持つメソッドの引数と戻り値で、型が省略可能(`T?`)か union の場所です。
ある型を「使われなかった」と数えるのは、その実行のどのプロセスも使わなかったときだけです。
raise で終わった呼び出しは何も返していないので、戻り値の回数には入れず、そういう呼び出しが何回あったかを行に出します。
サンプリングが手放したメソッドの行は、回数のあとに `before it was let go` と出ます。その行は、手放したあとの呼び出しについて何も言っていません。

## `untyped` と書いたシグネチャ

シグネチャが `untyped` と書いた場所では、型チェッカーはどんな値も受け入れます。
だからどの呼び出しもずれにならず、レポートは何も言いません。
`--untyped` はそういう場所を、そこで呼び出しが渡した形と一緒に並べます。

```console
$ bundle exec sigtap run --untyped -- bundle exec rake test
...
untyped: Depot.store: argument note, calls gave String, nil (4 calls) at lib/depot.rb:25
untyped: Depot.store: return, calls returned Integer, String (3 calls) at lib/depot.rb:25
```

1 行は本当の型を書くための証拠で、どの型にするかは読む人が決めます。
この実行の呼び出しが、コードの受け取るすべての形を見せたとは限りません。
これはずれではないので、`--fail` も最後の行も数えません。
JSON の行は `{"untyped": {"method", "where", "given", "calls", "at", "seen"}}` です。
`seen` には、形ごとに、それを渡した呼び出しの数と、最初の呼び出しの行が入ります。
その行は、呼び出しの始まりになったテストやスクリプトの行です。呼び出し元が型チェックの対象でないコードなら、呼び出し元の行です。

sigtap が見るのは、オーバーロードが 1 つのシグネチャを持つメソッドの引数と戻り値で、型が `untyped` そのものの場所です。
ほかの型の中の `untyped`(`Array[untyped]`、`untyped?`)は並べません。
1 行に出す形は 6 つまでで、呼び出しがそれより多くの形を渡したときは最後に `...` を付けます。
raise で終わった呼び出しは何も返していないので、戻り値の回数には入れません。
`--untyped` はサンプリングを変えません。
サンプリングが手放したメソッドも、それまでに見た形を残し、行に `before it was let go` と出ます。

## ライブラリのコードが書くインスタンス変数

プロジェクト自身の書き込みから導いたインスタンス変数の型は、プロジェクトの外のコードがその変数を書かない間だけ成り立ちます。
`--ivars` は、プロジェクトのシグネチャが `untyped` でない型を付けたインスタンス変数について、プロジェクトのクラスのオブジェクトへのそうした書き込みを見ます。

self がそうしたオブジェクトであるライブラリのフレームは、始まったときの変数の値を覚えておき、終わるまでに変わったものをそのフレームの書き込みとします。
`instance_variable_set` のような、そのオブジェクトへの C の呼び出しも同じです。
その中にあるプロジェクトのフレーム、たとえばライブラリが yield したブロックや、ライブラリが呼んだプロジェクト自身の writer は、プロジェクト自身の書き込みなので数えません。
Ruby のリフレクションのメソッドを通した書き込みも、それを呼んだライブラリのメソッドの書き込みとして数えます。

書き込みはそれぞれ `refuted: H_lib_ivar_frame: Class @name written by file:line (Owner#method) (n times)` という行になり、`--fail` はこれを数えます。
Rails がモデルに生成するメソッド(属性、関連、リレーションのメソッド)による書き込みは、代わりに `H_rails_generated` という名前になります。
これはすべてのライブラリではなく、Rails の約束の上に立つ仮説だからです。
次の 2 つの書き込みは仮説が自分で定めた例外で、`--fail` が数えない `modeled:` の行になります。
Action View がビューにコントローラーの変数を渡すことと、コントローラーのテストでリクエストの間にコントローラーの変数を消すことです。
JSON の行は `{"written": {"hypothesis", "subject", "by", "count"}}` と `{"modeled": {"reason", "subject", "by", "count"}}` です。

`--ivars` は見ているオブジェクトがある間すべての呼び出しと戻りをトレースするので、実行には何倍もの時間がかかります。
毎回の実行ではなく、仮説を確かめるときに使ってください。

## 何を見るか

クラスの本体が `Steepfile` の検査するフォルダかファイル(`check "lib"`、`check "lib/shop/cart.rb"`)にあり、シグネチャのフォルダ(`signature "sig"`)に宣言があり、Ruby で書かれているメソッドを見ます。
`Steepfile` がないときのフォルダは `lib` と `sig` です。
シグネチャに `%a{rbs:test:skip}` が付いたメソッドは検査しません。

未リリース版の sigtap を rbs 4.3 と組み合わせると、メソッドまたは呼び出しに一致するオーバーロードに `%a{implicitly-returns-nil}` が付いている場合、戻り値として `nil` を許容します。
たとえば、戻り値の型が `String` でも、この注釈があれば `nil` を返せます。
注釈がなければ、型の不一致として報告します。

本体のないクラス(`Tag = Data.define(:name) do ... end`、`Struct.new`、`Class.new`)は、それを囲むクラスの本体が終わったときに見始めます。

レポートは、シグネチャに書いてあるのに sigtap が見なかったものも出します。

```
not watched: 4 methods run in C (attr_reader and its like, members of a Data or a Struct)
not watched: 2 methods have a parameter with no name
not watched: 1 class with signatures was not loaded
not watched: 1 class has no class body in the checked code (a class of a library or of Ruby that the signatures describe)
5 findings: 21 methods of 3 classes watched in 1 process, 18 calls, each checked
```

最後の行は、プロジェクトが自分のものでないコードに書いたシグネチャの話です。
`sig-deps` に置いた、ライブラリのクラスのスタブがそうです。
sigtap は、そういうシグネチャをライブラリと照らし合わせません。

見始めることができなかったプロセスにも、止めたエラーと一緒に行が出ます。

```
not watched: 1 process: Gem::ConflictError: Unable to activate rbs-4.2.0, because prism-1.5.3 conflicts with prism (>= 1.6.0)
```

sigtap は、見るプロセスの中で rbs を読み込みます。だから、そのプロセスが rbs を読み込めなければなりません。
この行のプロセスは、`bundle exec` なしで始めたテストでした。sigtap がバンドルの rbs を求める前に、Ruby に付いてくる prism を読み込んでいました。
最後の行は、こういうプロセスを数えません。
`--fail` は、この行があると失敗にします。何も見なかった実行は、何も確かめていないからです。

シェルを介して子プロセスで `ruby -r` を実行すると、sigtap の起動前に Ruby がチェック対象のファイルを読み込むことがあります。
レポートには最初に読み込まれた対象ファイルの名前が出て、その後の呼び出しを計測できた場合でも `--fail` は 1 で終了します。
先に読み込んだファイルが登録した終了処理は、sigtap がレポートを書いた後に実行されることがあります。
その時点でチェック対象ファイルのクラス定義や Ruby メソッドが実行されると、sigtap は計測漏れを報告し、`--fail` を指定した場合は失敗として扱います。
終了処理の呼び出しも計測するには、`sigtap run -- ruby -r./helper test.rb` のように直接実行するか、`require` をスクリプトの中に移してください。

`--methods` は、その 1 つ 1 つと、見たメソッドの 1 つ 1 つを名前で出します。

```
watched (2 calls): Edges::Tag#shout
not watched: Edges::Box#content: runs in C
not watched: Edges::Ghost: was not loaded
```

名前とエラーが付いた `not watched:` の行は、sigtap が見ている途中でうまくいかなかったものです。
シグネチャが読み込めないときもこの行が出て、そのときは何も見ません。
どちらの場合もコードはそのまま動きます。

## 限界

- **Ruby のコードとして動かないメソッドは見ません。** `attr_reader`、`attr_writer`、`Data` や `Struct` のメンバーがそうです。名前のない引数(`*`、`**`、`...`、分解して受ける引数)を持つメソッドも見ません。レポートはその数を出し、`--methods` は名前を出します。
- **ブロックは見ません。** sigtap が検査するのは呼び出しの引数と戻り値です。メソッドがブロックに渡す値と、ブロックが返す値は検査しません。
- **配列とハッシュを記録する範囲には上限があります。**
  呼び出し前に、通常の配列は要素を、通常のハッシュは値を記録します。
  入れ子の配列とハッシュをたどるのは、深さ 8 まで、1 回の呼び出しで合計 400 要素までです。
  残りの要素数を超える引数は浅くコピーします。
  上限を超えた部分や、ハッシュのキー、サブクラスのインスタンス、特異メソッドを持つオブジェクトの変更は検査に影響することがあります。
- **省略できる引数の nil は、既定値かもしれません。** TracePoint には、既定値が入ったあとの引数が見えます。既定値が nil にならない値で書かれているとき(`loud: false`)、そこにある nil は呼び出し側が渡したものなので検査します。それ以外(`greeting = nil`、`limit = default_limit`)の nil は「渡されなかった」と読みます。
- **throw のあとの nil は検査しません。** `raise` や `throw` で抜けたメソッドは、TracePoint には nil を返したように見えます。sigtap は raise と、それを受けた rescue 節を数えるので、呼び出しを終わらせた raise と、メソッドが自分で rescue したあとに返した nil を見分けます。`throw` と `catch` は TracePoint に伝わりません。メソッドが動いている間に throw があり、nil が返ったときは、引数だけを検査します。C のコードが rescue 節なしで受けた raise や、`ensure` の中の `return` で終わった raise のあとも同じです。
- **形はクラスで、型はそれより細かいことがあります。** クラスが同じ 2 つの呼び出しは同じ形で、sigtap は最初の 1 つを検査します。Symbol と `true` と `false` は値で分けるので、`:asc | :desc` は届いたシンボルごとに検査します。同じクラスのほかの値を区別する型(`1 | 2`、タプル、レコード)は、最初の値がシグネチャに合っているあいだ、その値だけで検査します。同じクラスのあとの値が起こすずれは見えないので、そういうずれのどれがレポートに出るかは、呼び出しの順番で変わります。`--sample all` はすべての呼び出しを検査します。
- **サンプリングはずれを見逃すことがあります。** 同じ形の呼び出しが 10,000 回続いたメソッドは手放し、そのプロセスではもう見ません。そのあとのずれはレポートに出ず、呼び出しの回数もそこで止まります。手放したメソッドの数は、レポートの最後の行に出ます。手放したメソッドの行には `before it was let go` と出ます。`--sample shapes` はメソッドを手放しません。
- **`exit!` で終わるプロセスや、KILL で終わるプロセスは何も書きません。** TERM や割り込みで終わるプロセスは、終わるときに、見たものを書きます。
- **プロセスグループ全体に送った TERM は、コマンドに 2 回届きます。** 送った側から 1 回、受け取った TERM を渡す sigtap から 1 回です。GNU の `timeout` はグループに送ります。`--foreground` を付けると sigtap だけに送ります。
- **外から来た例外は、検査が終わるのを待ちます。** sigtap が呼び出しを検査している間に届いたタイムアウト、`Thread#raise`、シグナルは、検査が終わったとき、その呼び出しが戻るところで上がります。検査は短く、例外がなくなることはありません。
- **長い配列は 100 個の要素で検査し、Enumerator はクラスだけで検査します。** 要素が 100 個を超える配列は、等間隔に選んだ要素を見ます。その間にある間違った要素は見えません。Enumerator は、何を渡すかを見るために動かすことをしません。動かすと、その Enumerator が読むものを使い切ってしまうからです。`Enumerator[String]` は「Enumerator であること」だけを検査します。
- sigtap は RBS::Test の型チェッカーを呼びます。これは公開 API ではないので、rbs はメジャーバージョン 1 つだけを許しています。

## かかる時間

各テストスイートを 1 回ずつ、共有のマシンで既定の `--sample shapes:10000` で動かした結果です。rbs 4.2.0、Ruby 3.4(bulldogger は Ruby 4.0)です。
時間は実行ごとに数十パーセント動きます。

| スイート | そのまま | sigtap つき | 見た呼び出し | 同じスイートの RBS::Test |
| --- | --- | --- | --- | --- |
| branchout(テスト 377 個、見たプロセス 62 個) | 19 秒 | 40 秒 | 84 万 1 千回、形は 2 万 5 千 | そのままの 11 倍 |
| bulldogger(テスト 196 個、スタックとローカル変数を読む) | 3 秒 | 4 秒 | 3 万 1 千回、形は 600 | そのままの 60 倍、テストが新しく 5 個落ちる |
| nukadoko の Ruby 版(テスト 290 個、見たプロセス 19 個) | 38 秒 | 63 秒 | 92 万 5 千回、形は 1 万 9 千 | そのままの 4 倍、テストが新しく 6 個落ちる |

sigtap なしで通るテストが、sigtap つきで落ちることはありませんでした。
RBS::Test の列は、RBS::Test の包みをそのまま使い、記録するだけで例外を上げない集め役を付け、間引きなしで動かした値です。各スイートの少し前のコミットで、その回の「そのまま」と比べています。
そこで sigtap が見逃すのは、Ruby が C で動かすメソッドと、間引きで手放したあとのずれです。

かかる時間は `--sample` の選び方で決まります。
2 つのスイートを、選び方ごとにもう 1 回ずつ Ruby 3.4 で動かしました。

| スイート | `shapes:10000` | `shapes` | `all` |
| --- | --- | --- | --- |
| branchout | 40 秒 | 42 秒 | 70 秒 |
| nukadoko の Ruby 版 | 63 秒 | 72 秒 | 104 秒 |

3 つの選び方は、どちらのスイートでも同じずれを報告しました。
branchout はずれなし、nukadoko はずれ 4 件です。
branchout のこの回で、`shapes:10000` は 10 個のメソッドを手放し、101 万回の呼び出しのうち 84 万 1 千回を見ました。

`sigtap run` は、コマンドを始める前にシグネチャを 1 回だけ読み込み、見るプロセスに必要な分を、その実行のフォルダの 1 つのファイルに書きます。
見るプロセスは、最初のクラス本体が終わったときにそのファイルを読み、シグネチャのファイルは読みません。
シグネチャに 65 のクラスがあるプロジェクトで、Ruby 3.4 で別々に測りました。
読み込みは 1 回で 0.8 秒、1 つのプロセスが rbs を読み込んでファイルを読むのに 0.2 秒でした。
プロセスごとにシグネチャを読み込んでいたときは、それぞれ 0.7 秒かかっていました。

## ライセンス

MIT
