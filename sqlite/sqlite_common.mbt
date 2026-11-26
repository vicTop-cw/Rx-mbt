// ============================================================================
// 本地 vendor 修复：daqing/sqlite@0.4.0 发布物缺失 SqlValue 枚举定义
// （sqlite_native.mbt / sqlite_js.mbt 均引用但无定义，native 目标编译报
//   Error:[4032] "The type SqlValue is undefined"）。
// 本文件补齐该类型，构造子形态与两处使用完全一致：
//   Null / Int(Int32) / Int64(Int64) / Double(Double) / Text(Bytes) / Blob(Bytes)
// ============================================================================

///|
/// SQLite 动态值：用于 bind 参数与 column 结果读取。
pub(all) enum SqlValue {
  Null
  Int(Int32)
  Int64(Int64)
  Double(Double)
  Text(Bytes)
  Blob(Bytes)
}

///|
/// 结构相等（各载荷类型均已实现 Eq）。供测试断言与下游值比对使用。
pub impl Eq for SqlValue with fn equal(x, y) {
  match (x, y) {
    (Null, Null) => true
    (Int(a), Int(b)) => a == b
    (Int64(a), Int64(b)) => a == b
    (Double(a), Double(b)) => a == b
    (Text(a), Text(b)) => a == b
    (Blob(a), Blob(b)) => a == b
    _ => false
  }
}

///|
/// Json → SqlValue（绑定参数用）：
/// `null→Null` / `number→Int64 或 Double`（int64 范围内的整数值走 Int64，与 js
/// node:sqlite 的整数绑定语义对齐）/ `string→Text` / `boolean→Int(0|1)` /
/// `object·array→Text`（JSON 文本）。
pub fn SqlValue::from_json(v : Json) -> SqlValue {
  match v {
    Null => Null
    Number(n, ..) =>
      if n == n.trunc() && n > -9.223372036854776e18 && n < 9.223372036854776e18 {
        Int64(n.to_int64())
      } else {
        Double(n)
      }
    String(s) => Text(@utf8.encode(s))
    True => Int(1)
    False => Int(0)
    _ => Text(@utf8.encode(Json::stringify(v)))
  }
}

///|
/// SqlValue → Json（行值用）：`Null→null` / `Int·Int64·Double→number` /
/// `Text→string` / `Blob→null`（Json 无 blob 形态；镜像/任务表均无 BLOB 列）。
pub fn SqlValue::to_json(self : SqlValue) -> Json {
  match self {
    Null => Json::null()
    Int(v) => Json::number(v.to_double())
    Int64(v) => Json::number(v.to_double())
    Double(v) => Json::number(v)
    Text(t) => Json::string(@utf8.decode_lossy(t))
    Blob(_) => Json::null()
  }
}
