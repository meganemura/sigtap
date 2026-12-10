# sigtap

コードを最後まで動かしながら、実際の呼び出しを RBS のシグネチャと照らし合わせます。

sigtap は、rbs に付いてくる実行時チェッカー [RBS::Test](https://github.com/ruby/rbs/blob/master/docs/sigs.md) を動かし、3 つの点を変えます。

- **コードを止めません。** RBS::Test は、シグネチャに合わない最初の呼び出しで例外を上げます。sigtap はずれを記録して呼び出しをそのまま返すので、1 回の実行ですべてのずれが見えます。
- **同じずれは 1 回だけ報告します。** 同じメソッドの同じ期待に合わない呼び出しは 1 行にまとめます。行に出るのは合わなかった値の形で、値そのものは出しません。
- **間引きます。** 検査は、検査される呼び出しよりずっと重い処理です。sigtap は、呼び出しの形(引数と戻り値のクラス)がそのメソッドで初めてのときだけ検査し、新しい形が出なくなったメソッドからは包みを外します。

シグネチャのフォルダ、検査するフォルダ、ライブラリはプロジェクトの `Steepfile` から読みます。
Steep をすでに使っているプロジェクトでは、設定するものはありません。

## はじめかた

```ruby
# Gemfile
gem "sigtap", group: :test, require: false
```

```console
$ bundle exec sigtap run -- bundle exec rake test
...
Shop::Cart#add: argument expected ::Integer, given Float (1 check)
Shop::Cart#total: return expected ::Integer, given Float (1 check)
Shop::Pricing.discount: argument expected ::String, given nil (1 check)
Shop::Pricing.label: return expected ::String, given nil (1 check)
4 findings: 3 classes watched in 1 process, 9 of 13 calls checked, 0 methods released
```

コマンドはいつもどおりに動き、その終了ステータスが `sigtap run` の終了ステータスになります。
レポートはコマンドの出力のあとに出ます。
1 行ごとに、コードが違うのか、シグネチャが違うのかを読む人が決めます。

sigtap は、コマンドが起動したすべての Ruby プロセスを見て、それぞれが見たものを足し合わせます。

## コマンド

- `sigtap run [options] -- COMMAND...` は COMMAND を見ながら動かし、レポートを出します。
  - `--sample POLICY`: `shapes:N` は、呼び出しの形がそのメソッドで初めてのときだけ検査し、同じ形の呼び出しが N 回続いたらそのメソッドを手放します。`shapes:0` は手放しません。`all` はすべての呼び出しを検査します。既定は `shapes:100` です。
  - `--skip NAMES`: 触らないクラスとメソッドをカンマで区切って書きます。例: `Shop::Cart,Shop::Cart#add,Shop::Pricing.discount`
  - `--fail`: コマンドが成功し、レポートが空でないときに 1 で終わります。
  - `--json`: レポートを JSON Lines で出します。
  - `--dir DIR`: 各プロセスが書いたファイルを DIR に残します。
- `sigtap report DIR [--json]` は、`run --dir` が残したフォルダのレポートを出します。レポートが空でないときは 1 で終わります。

## 何を見るか

クラスの本体が `Steepfile` の検査するフォルダ(`check "lib"`)にあり、シグネチャのフォルダ(`signature "sig"`)に宣言があるクラスを見ます。
`Steepfile` がないときは `lib` と `sig` です。

`not watched:` の行は、sigtap が見られなかったものと、その理由です。
どちらの場合もコードはそのまま動きます。

- シグネチャが読み込めないとき。何も見ません。
- 自分の `name` メソッドを定義しているクラス。RBS::Test はクラスに名前をたずねます。

## 限界

- **包みはスタックのフレームを 1 つ増やします。** RBS::Test は、メソッドを同じ名前のメソッドで包みます。呼び出し元を読むコード(`caller_locations(1, 1)`)には包みが見えます。そのメソッドは `--skip` で外すか、シグネチャに `%a{rbs:test:skip}` を付けます。
- **間引きはずれを見逃すことがあります。** 手放したメソッドは、そのプロセスではもう見ません。`--sample all` はすべての呼び出しを見ますが、RBS::Test と同じだけ重くなります。
- **`exit!` で終わるプロセスや、kill されたプロセスは何も書きません。**
- sigtap は RBS::Test の tester と hook に沿っています。これは公開 API ではないので、rbs はメジャーバージョン 1 つだけを許しています。

## かかる時間

各テストスイートを 1 回ずつ、Ruby 3.4、rbs 4.2.0、共有のマシンで動かした結果です。
時間は実行ごとに数十パーセント動きます。

| スイート | そのまま | RBS::Test | sigtap | 見つけたずれ: RBS::Test、sigtap |
| --- | --- | --- | --- | --- |
| branchout(テスト 377 個、見たプロセス 62 個) | 36 秒 | 403 秒 | 97 秒 | 32、29 |
| bulldogger(テスト 196 個、Ruby 4.0) | 5 秒 | 325 秒 | 38 秒 | 13、9 |

RBS::Test の列は、記録するだけで例外を上げない集め役を使い、RBS::Test の包みをそのまま、間引きなしで動かした値です。
見るプロセスは、どれもシグネチャの読み込みに時間を使います。ここでは約 0.8 秒です。

## ライセンス

MIT
