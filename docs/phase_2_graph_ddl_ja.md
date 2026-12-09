# Phase 2: グラフ型 DDL

[English](phase_2_graph_ddl_en.md)

`gql.execute_ddl(text)` は呼出し元の権限で GQL のカタログ文を1つ実行し、SQL の
`void` を返す。`gql.execute` と異なり、グラフ引数や結果列の定義は不要。
DDL は呼出し元のトランザクションに参加する。

```sql
SELECT gql.execute_ddl($gql$
    CREATE GRAPH "directory" {
        (:Person {name :: STRING NOT NULL, age :: INTEGER}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF {since :: BIGINT}]->(:Team)
    }
$gql$);

SELECT * FROM gql.execute('directory',
    'INSERT (p:Person {name: ''Ana'', age: 31}) RETURN GRAPH_ID(p)')
    AS t(id gql.graphid);
```

`CREATE GRAPH scratch ANY` は開放グラフ（`GG01`）を作る。
`gql.request` は[無損失の型付き形式](phase_2g_property_types_ja.md#型付き開放グラフ)で作成する。
直接の `gql.execute_ddl` は `gql.create_graph('scratch')` と同じく、既定で JSONB を使う。
`ANY GRAPH` と `ANY PROPERTY GRAPH` は `ANY` と同じ。
`CREATE GRAPH name { ... }` はインライン型（`GG03`）で閉鎖グラフを作る。
要素型はカンマで区切って指定し、すべて省略することもできる。
`CREATE GRAPH name {}` は `ANY` と異なり、ノードもエッジも許可しない閉鎖グラフを作る。
インライン型の波括弧の前には `GRAPH` または `PROPERTY GRAPH` を置ける。
開放型・インライン型の前には `TYPED` または `::` を置ける。名前は大文字小文字を区別する。
グラフ名・グラフ型名・要素型名・PostgreSQL のスキーマ修飾子・ノードやエッジのラベル・
プロパティキーは、区切りなしでも二重引用符で囲んでも
`` (:`Cost center` {`employee count` INTEGER}) `` のようにバッククォートで囲んでも記述できる。
[クエリのリテラル](phase_2a_query_ja.md#対応機能表)と同じエスケープが使える。
名前は空であってはならない。グラフ名・ラベル・プロパティキー・要素型名とその別名は復号後に127文字までとする。
ISO GQL ではノード型の局所別名と端点での別名参照は区切りなしで記述する。pggql は区切り付きの形も受理し、
`gql.flag` は各開始区切りに `PGGQL_DELIMITED_NODE_TYPE_ALIAS` を報告する。
名前付きグラフ型とその PostgreSQL のスキーマ修飾子には、引き続き PostgreSQL の識別子上限（既定63バイト）が適用される。
予約語を名前やラベルに使う場合は引用し、移植性が必要なら局所別名の予約語は改名する。
区切りなしの予約語を名前に使う保存済みの宣言は、`LIKE` や `COPY OF` で再利用する前に
宣言し直す必要がある。オープングラフから `LIKE` で推論する場合は自動で引用する。
復号後の名前に禁止文字を含む宣言も、再利用前に名前を変更する。オープングラフの `LIKE` は、
観測したラベルやプロパティキーに禁止文字がある場合、不正な宣言を生成せずにエラーを返す。
`gql.execute_ddl` では、カタログ変更文1つに `CREATE` と `DROP` の句をセミコロンなしで連ねられる。
句は記述順に実行され、先行する句の変更を参照できる。エラーが発生すると文全体をロールバックする。
読取り専用トランザクションでは、条件付きの句が何も変更しない場合も `25G03` で拒否する。
末尾のセミコロンは1つまで。文は65,536バイト、要素型は宣言ごとに64個、プロパティは型ごとに64個まで。

[GQL リクエストの入口](phase_2a_query_ja.md#リクエストのセッション) からも
同じ文を実行できる。`SELECT gql.request('CREATE GRAPH scratch ANY')` のように
列定義リストなしで指定し、結果行は返さない。
開放グラフの作成・置換とグラフの削除だけからなる要求は、クエリと同じ2 MiBまで受け付ける。
`gql.flag` にも同じ上限を適用する。他の形式を含むカタログ文は引き続き64 KiBまで。
要求では実行や SQL の列定義リストの拒否より先に、文全体の構文を検査する。
不正な区切り記号、グラフの宣言や削除に続く
余分なトークン、不完全な `AS COPY OF` の句には、状態説明付きの `42000` を返す。
グラフ名のカタログ上の親を解決できない場合も同様で、`DROP GRAPH IF EXISTS` でも
エラーとなる（§12.4～§12.5、§17.1、§17.6）。読み取り専用トランザクションでも、
`gql.request` はグラフの存在と権限を検査した後で、実行を `25G03` で拒否する
（§4.7.3、§12.1）。条件なしの重複作成や存在しないグラフの削除、権限不足には引き続き
`42000` を返す。検査では先行する句の変更を考慮するが、カタログ自体は変更しない。
書き込み可能なトランザクションでも、開放グラフの作成とグラフの削除のみを連ねた要求では、
全句の存在と権限の検査が終わるまで実行しない。後続の句が無効なら、先行する句の警告も
SQL の DDL イベントトリガーも発生しない。実行する作成に格納用の `gql.create_graph(text)` の
実行権限がなければ、同じ句列や置換で削除処理を始める前に SQL の `42501` を返す。
事前検査はカタログ DDL と同じグラフ名のロックを
取得し、実行時にも格納先と権限を検査する。グラフとグラフ型が混在する要求でも、
ルート内の異種オブジェクト間の名前の衝突は実行前に検査する。
`gql.request` の `DROP GRAPH` が指定した名前がグラフ型を指す場合は、
`IF EXISTS` があっても状態説明付きの `42000` を返す（§17.2）。
警告 `01G03` の対象は、指定した名前が存在しない場合に限る。
グラフデータの複製や任意機能のカタログ手続呼び出しは引き続き未対応（`0A000`）。
直接の `gql.execute_ddl` は GQL の状態説明を添えない。

この SQL インターフェースでは GQL カタログにルートスキーマが1つあり、ホームスキーマと
現在のスキーマを兼ねる。`scratch`、`/scratch`、`./scratch`、`CURRENT_SCHEMA/scratch`、
`HOME_SCHEMA/scratch` は同じグラフを指す。同じ接頭辞を `LIKE` の参照先や、既定で
`public` に格納されるグラフ型名にも指定できる。グラフ名に続く型を長いカタログパスと
区別するには、`CREATE GRAPH /scratch TYPED /MyType` と書く。`TYPED` のない曖昧な
`/MyType`・`./MyType` は、末尾の `SESSION CLOSE` の直前でも未対応（`0A000`）となる。
`public` 以外の型には従来の PostgreSQL 拡張構文 `schema.type` を使える。
グラフとルートのグラフ型は名前辞書を共有する（§4.2.5.3）。別種のルートオブジェクトが
同じ名前を使用中なら、`IF NOT EXISTS` や `OR REPLACE` でも `42000` で拒否する。
名前を再利用するには既存オブジェクトを先に削除する。通常の SQL 型と `public` 以外の
グラフ型はルートのグラフ名を占有しない。他のカタログパスや GQL セッションによる
スキーマ変更は未対応。`gql.query` と `gql.execute` のグラフ引数には引用符やパス接頭辞なしで
復号後のグラフ名をそのまま指定する。

短い名前は通常、同名の PostgreSQL スキーマを使う。無関係な SQL スキーマと名前が重なる場合や、
PostgreSQL のバイト上限を超える場合、`pg_` で始まる場合、生成別名の形式に該当する場合は、
GQL DDL が別の格納スキーマを使う。無関係なスキーマを後から改名・削除しても、グラフの格納先は変わらない。
`gql.graphs` は論理名 `graph_name` と格納先 `storage_schema` を表示する。
SQL の `GRANT`、RLS ポリシー、`gql.nodes` などの下位ストレージ関数では `storage_schema` を使う。
別名で格納するスキーマは改名せず、管理用の `_graph.format` 列コメントは変更しないこと。
列コメントには復号後の名前が記録され、`pg_dump`／`pg_restore` で保持される。
無関係な SQL スキーマが生成された別名を占有していれば、`gql.request` は別の格納名を割り当てる。
先に試した格納名が後から空いても、作成済みのグラフは引き続き論理名で解決する。
無関係な SQL スキーマがその別名を使用していても、`gql.request` で存在しない論理グラフを削除すると
`42000`、`IF EXISTS` 付きでは `01G03` を返す。別名で格納するグラフの
作成・置換には GQL DDL を使う。SQL の `gql.create_graph` は物理スキーマを作成する
ヘルパーであり、同じ論理名の2つ目のグラフは作成できない。

- pggql ではラベル集合の完全一致を求める。ノードのラベル集合は、過不足なく宣言の
  いずれか1つに一致しなければならない。ノード型宣言でラベルをすべて省略すると空集合を宣言し、
  ラベルのないノードだけに一致する。
  ノード型宣言の `:`、`IS`、`LABELS` の後には、1〜16個のラベルを `&` で区切って
  指定できる。`LABEL` の後には1つだけ指定する。集合では大文字小文字を区別し、順序は問わない。
  集合内のラベルの重複や同じ集合の重複宣言は不可（空集合も同様）だが、
  異なる集合に同じラベルを含めてよい。
  エッジのラベルは従来どおり1つだけで、`:`、`IS`、`LABEL`、`LABELS` で導入する。
  宣言のない種類の表には書き込めない。
- プロパティは宣言されたキーだけを許可する。型は `BOOLEAN`、`INTEGER`、`BIGINT`、
  `DECIMAL`、`FLOAT`、`STRING` に対応する。別表記の `BOOL`、`INT`、`SIGNED INTEGER`、
  `VARCHAR` も使える。SQL で明示する制約と同じ
  [厳密な JSONB の規則](phase_2i_property_constraints_ja.md)で検査する。
  プロパティ型の前の `::` や `TYPED` は省略可。任意項目はキーの欠落や JSON null を
  許し、`NOT NULL` はいずれも拒否する。同じキーを複数の要素型で宣言する場合、
  スカラー型は一致させるが、NULL 可否は異なってよい。保存値は暗黙変換しない。
- ノード型の宣言には `NODE TYPE EmployeeType (:Person & Employee {name STRING NOT NULL})`
  のように名前を付けられる。`TYPE` は省略可能で、`VERTEX` は `NODE` と同義。
  ノード型名は大文字小文字を区別する。同じグラフ型内のノード型間で
  一意であればよく、ラベル名・グラフ名・名前付きグラフ型の名前とは別に扱う。
  型名を付けてもラベルは追加されず、同じラベル集合の重複宣言はできない。
  パターン形式では、名前付き・匿名のどちらのノード型にも、`(employee :Person & Employee)` のように
  ラベルの前に局所別名を指定できる。端点参照には、別名があれば別名を、なければ型名を使う。
  端点参照に使う名前はグラフ型内で一意にする。ノード型パターンでは、`()` や
  `NODE TYPE Unlabeled (local)` のようにラベルとプロパティの両方を省略できる。
  `({note STRING NOT NULL})` のようにプロパティだけを宣言することもできる。
- ノード型は句形式（`GG02`）でも宣言できる。
  `{NODE|VERTEX} [TYPE] [name] [ラベル指定句] [プロパティ宣言] [AS alias]`
  と書く。匿名の句にはラベル集合かプロパティ宣言ブロックが必要。
  たとえば `VERTEX {note STRING NOT NULL} AS local` は必須プロパティのあるラベルなしの
  ノード型を、`NODE TYPE Unlabeled` はプロパティもないノード型を宣言する。
  句形式では、局所別名は `AS` の後に置く。`NODE TYPE "Type"` のように囲んだ型名を
  端点から参照する場合は、通常識別子で局所別名を指定する。
- ノード型のパターン形式・句形式ともに `[キーラベル集合句] IMPLIES [含意ラベル集合句]` を
  指定できる（`=>` も同じ）。集合を指定する場合は `:`、`IS`、`LABEL`、
  `LABELS` のいずれかで始める。両集合に同じラベルを含めることはできず、合計16個まで指定できる。
  最終ラベル集合は両集合の和集合であり、一方を省略すると指定した集合のみとなる。
  `(:A IMPLIES {p STRING})` はキー集合のみ、`(=> :A & B)` や
  `NODE TYPE EmployeeType IMPLIES IS Person & Employee` は含意ラベル集合のみを指定する。
  両方を省略すると最終ラベル集合は空になる。たとえば `(=> {note STRING NOT NULL})` や
  `NODE => {note STRING NOT NULL} AS local` は必須プロパティのみを宣言する。
  集合もプロパティ宣言ブロックもない含意は、パターン形式 (`(=>)`) または名前付きの句形式
  (`NODE Blank =>`) で指定できるが、匿名の句形式 (`NODE =>` や `NODE => AS local`) では指定できない。
  キーを省略しても、端点参照用の空のキー集合は作らない。プロパティ宣言、型名、別名は他のノード型と同様に
  指定できる。pggql の DDL の規則では、GQL と直接 SQL のどちらの書込みでも最終集合全体を
  指定する必要がある。ラベルの自動追加は行わない。
  ラベル集合による端点参照が曖昧にならないよう、ある型のキー集合または最終集合は、
  別の型の明示的なキー集合や最終集合と同一にできない。
  保存された宣言は元の表記を保持し、`LIKE` や `COPY OF` でもその表記を使う。
  キー集合を省略した匿名の含意を指定するには `(=> :B)` や `NODE => :B` と書く。
  `IMPLIES` を型名やラベルにするには `NODE "IMPLIES" :B` や
  `NODE LABEL LABEL "IMPLIES"` と書く。通常識別子の別名には予約語を使えない。
- 有向エッジ型のパターンには `[DIRECTED] EDGE [TYPE] name` または
  `[DIRECTED] RELATIONSHIP [TYPE] name` を前置できる。この部分を省略すると匿名型になる。
  エッジ型名は大文字小文字を区別する。同じエッジラベルの端点の組に限って
  型名を再利用できる。ノード型名・別名・ラベルと同じ綴りでもよい。型名を付けてもラベルは追加されず、
  端点やクエリから参照できる名前にもならない。書込みやクエリでは宣言済みのエッジラベルを使う。
- 有向エッジ型パターンの始点と終点には、ノード型の参照 `(employee)`、ラベル集合による参照
  `(:Person)`、または `()` を個別に指定できる。名前による参照はノード型の最終ラベル集合を指し、
  同じ綴りのラベル名に読み替えることはない。ラベル集合による参照は、型の最終集合または
  明示的なキー集合の全体と一致しなければならない。どちらで参照しても、
  端点のラベルは最終集合に完全一致する必要がある。
  同じグラフ型内で後に現れるノード型宣言も参照できる。
  端点パターン内ではプロパティやノード型を宣言しない。
  上の `MEMBER_OF` は `Person` から `Team` へのエッジだけを許可し、逆方向は許可しない。
  左向きの `(:Team)<-[:MEMBER_OF {since :: BIGINT}]-(:Person)` も同じ宣言になる。
  複数の組が互いに重ならず、プロパティのキー・型・NULL 可否が同じなら、
  1つのエッジラベルに複数の有向端点の組を宣言できる。書込みは組全体に一致する必要があり、
  `A -> B` と `C -> D` を宣言しても `A -> D` は許可しない。
- パターンのどちらの端点でも、`(:Employee IMPLIES :Person)` や
  `(:Employee => :Person)` のようにノード型と同じラベル含意構文を使える。
  指定したキー集合（省略時は明示的なキーなし）と、含意から得られる最終集合の両方が、
  同じノード型宣言と完全一致する必要がある。`(:Employee IMPLIES :Person)` の型を
  キーだけで参照するには `(:Employee)` を使う。`(:Employee =>)` では最終集合も
  `Employee` だけでなければならない。`(=> :Person)` はキーなしで最終集合が
  `Person` だけの型を参照し、含意を使わない `(:Person)` の宣言にも一致する。
  `(=>)` は宣言済みのラベルなしの型を参照するが、`()` は引き続き端点型を制限しない。
  同じ端点に型名や別名と含意の両方は指定できない。キーを省略する場合は端点の先頭に `=>` を書く。
  `LIKE` や `COPY OF` で再利用するときも保存された宣言の表記は変わらない。
- 有向エッジ型は句形式（`GG02`）でも宣言できる。
  `DIRECTED {EDGE|RELATIONSHIP} [TYPE] [name] <ラベル指定句> [プロパティ宣言] CONNECTING (source TO destination)`
  と書く。ラベルとプロパティはエッジ型パターンの角括弧内と同じ構文を使う。
  `source TO destination` の代わりに `source -> destination` または
  `destination <- source` を使える。端点にはノード型名または別名を指定し、
  ラベル集合や `()` は指定できない。後に現れる宣言も参照でき、パターンと同じ規則で端点を解決・検査する。
- 有向エッジ型のパターン形式・句形式ともに `[キーラベル句] IMPLIES [含意ラベル句]` を
  指定できる（`=>` も同じ）。片側だけに `:`、`IS`、`LABEL`、`LABELS` のいずれかで
  始まる単一ラベル句を指定する。たとえば `-[:E IMPLIES {p STRING}]->` はキーラベルのみ、
  `-[IMPLIES :E]->` は含意ラベルのみを指定する。書込みやクエリではこのラベルだけを使い、
  ラベルや別名は追加しない。プロパティと端点の制約は含意なしのエッジと同じで、
  `LIKE` や `COPY OF` で再利用するときも保存された宣言の表記は変わらない。
  `DIRECTED EDGE "IMPLIES" :E CONNECTING (...)` の
  型名は `IMPLIES` で、含意ラベルのみの匿名宣言は `DIRECTED EDGE => :E CONNECTING (...)` と書く。
  `DIRECTED EDGE LABELS LABEL "IMPLIES" CONNECTING (...)` は型名 `LABELS`、
  ラベル `IMPLIES` となる。ラベル `LABEL` をキーラベルのみに持つ匿名宣言は
  `DIRECTED EDGE LABELS LABEL => CONNECTING (...)` と書く。

```sql
SELECT gql.execute_ddl($gql$
    CREATE GRAPH staffing {
        DIRECTED EDGE TYPE Assignment IMPLIES LABEL ASSIGNED_TO CONNECTING (employee TO TeamType),
        NODE TYPE EmployeeType LABEL Employee IMPLIES :Person {name STRING NOT NULL} AS employee,
        (:Person),
        NODE TeamType (:Team)
    }
$gql$);
```

`staffing` では、`Employee` のない `Person` も有効なノードだが、`ASSIGNED_TO` の始点にはなれない。
パターンの端点では、`(employee)`、`(:Employee)`、`(:Person & Employee)` のいずれも両ラベルを要求する。
`(:Person)` は別に宣言した単一ラベルの型を参照する。
複数ラベルのノード型を宣言した閉鎖グラフでは、GQL と直接 SQL のどちらの書込みでも、
ノードのラベル配列は `C` 照合順序に整列して格納する。開放グラフと、複数ラベルのノード型がない
閉鎖グラフの動作は変わらない。

ラベルとプロパティは PostgreSQL の `CHECK` 制約で検査する（`23514`）。
端点型を持つグラフでは、非公開のヒープ表にエッジの ID・端点・ラベルと、
必要に応じて一致した端点の組を保持し、
ネイティブなノード表の `(id, labels)` に対する複合外部キーで端点型を両方向から守る。
型に合わないエッジの挿入・ラベル変更は `23503`、接続中のエッジを無効にするノードのラベル変更は、
RLS でそのエッジが不可視でも `23001` となる。ロックと制約は並行書込みを含む GQL・直接 SQL の
双方に適用され、従来の ACL と端点の可視性チェックも維持する。

端点型を持つグラフにはエッジごとに1行が追加されるが、独立したカタログや `native-v2` の変更はない。
完全な論理ダンプからは非公開表と制約も復元される。
開放グラフ、および全端点が無制限の閉鎖グラフには非公開表を作らない。
クエリのプロパティの自動型付けはない。他の SQL 制約と同じく、権限を持つ表所有者は
SQL で制約を変更・削除できる。

## 名前付きグラフ型

```sql
CREATE SCHEMA graph_types;

SELECT gql.execute_ddl($gql$
    CREATE GRAPH TYPE graph_types."Directory" AS {
        (:Person {name :: STRING NOT NULL}),
        (:Team {name :: STRING}),
        (:Person)-[:MEMBER_OF]->(:Team)
    }
$gql$);

SELECT gql.execute_ddl('CREATE GRAPH staff TYPED graph_types."Directory"');
SELECT gql.execute_ddl('CREATE GRAPH contractors TYPED graph_types."Directory"');
```

定義の前の `AS` と、型参照の前の `TYPED` または `::` は省略できる。
`CREATE GRAPH TYPE graph_types.Empty {}` は、要素型を持たない名前付き型を作る。
名前付き型とインライン型で空の `{}` を使う構文は pggql の拡張で、
`gql.flag` は開き波括弧に `PGGQL_EMPTY_GRAPH_TYPE` を報告する。
型名だけを指定すると SQL の `search_path` に関係なく `public.name` を参照する。
`schema.name` で別の永続 PostgreSQL スキーマを指定でき、いずれの識別子も大文字小文字を区別する。
型の作成には所属スキーマの `CREATE`、型を使ったグラフの作成にはスキーマと型の `USAGE`、
およびグラフ用スキーマを作るためのデータベースの `CREATE` が必要。
型の権限は PostgreSQL のドメインに従い、通常は `PUBLIC` に `USAGE` が付与される。
`GRANT`／`REVOKE USAGE ON DOMAIN` で制御できる。グラフのデータ、所有権、ポリシーは共有しない。

`DROP GRAPH TYPE graph_types."Directory"` は PostgreSQL の `DROP DOMAIN ... RESTRICT` を使う。
型またはその所属スキーマの所有権（または同等の権限）が必要で、依存するグラフが1つでもあれば
`2BP01` で失敗する。グラフを削除すると依存関係は消えるが、型は残る。
定義と依存関係は PostgreSQL のメタデータに保存され、完全な論理ダンプから復元される。
ノードやエッジごとの追加コストはインライン型の制約と同じ。
基盤となるドメインの定義を直接 SQL で変更したり、依存関係を連鎖削除したりする操作は GQL API の対象外。

### 名前付き型の複製

```sql
SELECT gql.execute_ddl(
    'CREATE GRAPH TYPE graph_types.Contractors AS COPY OF graph_types."Directory"');
```

`AS` は省略できる。`COPY OF` は要素型名、ノード型の別名、キーラベル集合と含意ラベル集合の区別を含む
ノード・エッジ・プロパティ・端点の宣言を複製する。グラフのデータや SQL ドメインの権限・所有権などの
SQL メタデータは複製しない。
複製元のスキーマと型の `USAGE`、複製先スキーマの `CREATE` が必要。
複製のトランザクションが終わるまで複製元の型を削除できないが、複製先は複製元に依存しない。
複製元を削除した後も、複製先を使ったグラフの作成、再複製、ダンプと復元ができる。

## グラフからの型の導出

```sql
SELECT gql.execute_ddl('CREATE GRAPH staff_test LIKE staff');
SELECT gql.execute_ddl('CREATE GRAPH TYPE graph_types.StaffSnapshot LIKE staff');
```

`LIKE` には引用符なしのグラフ名を指定する。派生先は空の閉鎖グラフまたは名前付き型となり、
元のグラフやその名前付き型には依存しない。データ・RLS ポリシー・SQL で直接設定した制約は複製しない。

**閉鎖グラフ**では、ノードやエッジを走査せず、作成時に保存した宣言を再利用する。
元がインライン型・名前付き型・`LIKE` のいずれで作成されていても、要素型名・ノード型の別名・
ラベル集合（キー集合と含意集合の区別を含む）・プロパティ・端点の宣言を引き継ぐ。
閉鎖型のメタデータや制約が残っているにもかかわらず
宣言が保存されていない旧形式のグラフは、開放グラフとして扱わず拒否する。

**開放グラフ**では、呼び出し文の一つの MVCC スナップショットにあるデータから型を推論する。
そのスナップショットにノードもエッジもなければ、推論した宣言は `{}` となり、
ノードもエッジも許可しない。空でないスナップショットでは次の規則が適用される。

- 空集合を含むノードのラベルの完全一致集合ごとに型を作る。ラベルの順序は問わない。
  エッジラベルごとに観測した有向端点ラベル集合の組をすべて保存し、直積には広げない。
  各組は64宣言の上限に含める。端点の空集合は任意の型ではなく、ラベルなしのノードだけに一致する。
- ノード型またはエッジラベルごとに観測したプロパティキーだけを許可する。同じエッジラベルの
  端点の組ではキーを共有する。JSON の真偽値・数値・文字列は、
  それぞれ `BOOLEAN`・精度を落とさない `DECIMAL`・`STRING` とする。欠落と JSON null は
  型の根拠にならない。ある要素型で null しか観測されないキーでも、同じスナップショット内の
  別のノード型またはエッジ型で観測したスカラー値から型を推論できる。同じキーの型は
  グラフ全体で一致しなければならない。グラフ全体で null しか観測されないキー、配列と
  オブジェクト、スカラー型の不一致は拒否する。推論したプロパティは、観測した全行に
  非 null の値があっても省略と null の両方を許可する。
- 結果は順序に依存しないインライン宣言で、観測したプロパティ値は含まれない。
  区切りなしで表せる名前はそのまま出力し、それ以外はエスケープしてバッククォートで囲む。
  ラベルとキーは復号後の名前で比較するため、例えばラベル `` `A&B` `` と
  2つのラベルからなる集合 `A&B` は異なる。空の名前、長すぎる名前、
  型数・ラベル数・プロパティ数・文長の上限を超える宣言、および閉鎖型で表現できないデータは拒否する。

これは pggql が対応する推論の範囲であり、ISO GQL への完全準拠を示すものではない。
開放グラフの観測データに対する `LIKE` のベンダー実装例は
[Ultipa のグラフ型の説明](https://www.ultipa.com/docs/gql/graph-types)を参照。

元のスキーマの `USAGE`、元の `_graph`・`nodes`・`edges` 表の `SELECT` に加え、
派生先に通常の作成権限が必要。元のグラフが使う名前付き型への権限は不要。
呼び出しロールに対する RLS がどちらかのデータ表で有効なら、開放グラフの推論は拒否し、
ポリシーで絞り込まれたデータから推論しない。閉鎖型の宣言の再利用には影響しない。
並行削除を防ぐロックはトランザクションの終了まで保持する。宣言は派生したグラフまたは
名前付き型に保存され、完全な論理ダンプから復元した後も `LIKE` や `COPY OF` で再利用できる。
ノードとエッジのネイティブ行形式は変わらない。

## 条件付き DDL

```sql
SELECT gql.execute_ddl('CREATE PROPERTY GRAPH TYPE IF NOT EXISTS graph_types.Small { (:Person) }');
SELECT gql.execute_ddl('CREATE GRAPH IF NOT EXISTS scratch TYPED graph_types.Small');
SELECT gql.execute_ddl('DROP PROPERTY GRAPH IF EXISTS scratch');
SELECT gql.execute_ddl('DROP GRAPH TYPE IF EXISTS graph_types.Small');
```

対応するすべての作成・削除構文で `GRAPH` の前の `PROPERTY` は省略できる。
`IF NOT EXISTS` は指定した種類のオブジェクトが存在すると PostgreSQL の `NOTICE` を出して作成を省略する。
文は解析するが、省略時には参照先の型を解決せず、定義の比較や既存オブジェクトの置き換えも行わない。
省略時も作成権限は必要。`DROP GRAPH IF EXISTS` は対象が存在しなければ警告 `01G03` を出して
削除を省略する。`DROP GRAPH TYPE IF EXISTS` は引き続き PostgreSQL の `NOTICE` を使う。
どちらの句も、グラフ型名と SQL オブジェクトの衝突、権限不足、
依存関係による削除エラーは抑制しない。

`gql.execute_ddl` と `gql.request` では、存在する論理グラフを通常の `CREATE GRAPH` で作成する場合と、
存在しないグラフを通常の `DROP GRAPH` で削除する場合に `42000` を返す（§4.7.3、§12.4～§12.5）。
`gql.request` は `DETAIL` に状態説明も添える（§4.9.2）。重複を報告する前に作成権限を確認する。
直接の `gql.execute_ddl` は、占有中の別名に格納先を作成する必要があれば引き続き物理名の衝突を報告する。

`gql.request` では、作成に必要な DB の `CREATE` 権限や、削除・置き換えに必要な格納スキーマの
所有権・`USAGE` 権限、`_graph`・`nodes`・`edges` の `SELECT` 権限がない場合にも `42000`
を返す（§4.2.4.2、§4.7.3）。`DETAIL` に状態説明を添え（§4.9.2）、DB または格納先の権限の
不足は `HINT` で案内する。
同じ検査で直接 SQL API は `42501` を返す。`gql.execute_ddl` の `EXECUTE` 権限不足は
要求からの呼出しでも PostgreSQL の `42501` のまま。いずれも実効 SQL ロールで検査する。

## グラフと型の置き換え

```sql
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH scratch { (:Person) }');
SELECT gql.execute_ddl('CREATE OR REPLACE GRAPH TYPE graph_types.Small { (:Person) }');
```

`OR REPLACE` は対象がなければ新規作成し、`IF NOT EXISTS` とは併用できない。
置き換えには所有権または同等の権限に加え、通常の作成権限が必要。
参照する宣言は旧オブジェクトの削除前に解決するため、型を導出できるグラフの `LIKE` と
名前付き型の `COPY OF` は自身を参照できる。

グラフを置き換えると、**新しい空のグラフ**になる。旧データ、ID、権限付与、
ポリシーは引き継がない。直接の `gql.execute_ddl` と旧格納形式では PostgreSQL の
`RESTRICT` を使うため、削除を妨げる依存があればエラーになり、依存先も削除しない。
`native-typed-v3` では、`gql.request` は SQL オブジェクトを残して旧グラフを
GQL カタログから取り除ける。エラーやロールバック時は旧グラフが残る。
名前付きグラフ型には引き続き PostgreSQL の `RESTRICT` を使う。

同じ名前に対する GQL の作成・置き換え・削除は、先行する呼出しのトランザクションの終了を待ってから
存在を判定する。グラフの置き換えと削除は、対象を GQL のアクセスロックで保持中の
トランザクションの終了も待つ。
同名 DDL のロックは `gql.create_graph` と `gql.drop_graph` にも適用するが、
`CREATE SCHEMA` や `CREATE DOMAIN` などの直接 SQL DDL は対象外。

## グラフの削除と現在の制限

`DROP GRAPH "directory"` はグラフの所有権または同等の権限が必要だが、DB の `CREATE`
権限は不要。`native-typed-v3` で SQL の依存関係や格納スキーマ内の別オブジェクトが
`RESTRICT` による物理削除を妨げる場合、`gql.request` は格納領域を残して
カタログ操作を完了する。旧グラフは `gql.graphs` から消え、旧 GQL 参照は無効になる。
置き換え後のグラフは別の格納スキーマを使う。元の SQL スキーマ・テーブル・依存ビューは
従来の SQL 権限で引き続き利用できる。トランザクションのロールバック時は旧グラフと
参照が復元される。SQL イベントトリガーのエラーなど、無関係なエラーは要求を失敗させる。

残された格納領域は、SQL 管理者が削除するまでディスクを使用する。後で掃除する必要があるなら、
グラフを削除する前に `gql.graphs.storage_schema` を記録しておく。
別の SQL 関数 `gql.drop_graph(storage_schema)` は従来どおり `DROP SCHEMA ... CASCADE`
を行い、スキーマ外の依存先も削除するため、格納領域と依存先が不要になったことを確認してから使う。
物理削除を妨げる依存がなければ、要求 API と直接 DDL のどちらも `RESTRICT` で格納領域を削除する。

型をその場で変更する操作、
無向エッジ型、ラベルなしまたは複数ラベルのエッジ型、
既存グラフのデータの複製は未対応。同じエッジラベルに複数の端点の組を指定する場合は、
互いに重ならず、プロパティ宣言が同じでなければならない。
ISO 規格の部分対応の範囲は[機能対応表](phase_2_features_ja.md)を参照。
構文は公開されている [OpenGQL の文法](https://github.com/opengql/grammar/blob/main/GQL.g4)
と照合したが、適合を表明するものではない。
