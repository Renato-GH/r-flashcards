# R_FlashcardsTests

Swift Testing，宿主为 macOS App（测试时 App 使用内存存储、不启动后台服务）。

| 前缀 | 覆盖 |
|------|------|
| `ModelsTests` | 内容校验、锁定字段合并、快照往返、线上日期规整 |
| `Generation*` | Responses 解码、构建器、生成队列状态机、golden set；`GenerationLiveEvalTests` 需 `RFC_LIVE_EVAL=1` |
| `Dictionary*` | 词典查询（跳转、拆分、截断，假后端 + 本机词典）、词典补正 |
| `Speech*` | 缓存键与命中、HTTP 请求、回退、语速映射 |
| `Review*` | FSRS 增量 = 重放、撤销、队列与统计、挖空、会话状态 |
| `Sync*` | 双设备合并（LWW、墓碑、复习并集、review.undo）、游标、outbox、导出导入 |
| `Capture*` | 去重、追加原句、Intent 文案 |
| `Library*` | 删除、编辑加锁、解除锁定 |
| `EndToEndLiveTests` | 真实服务端到端；需 `RFC_LIVE_EVAL=1` |

```bash
./build.sh test                                               # 全部单元测试
./build.sh eval                                               # 含 live eval 与端到端
EVAL_ONLY=R_FlashcardsTests/EndToEndLiveTests ./build.sh eval # 只跑一个 suite
```

live 测试只按变量名读取 `FLASHCARDS_DEEPSEEK_API_KEY` / `FLASHCARDS_OPENAI_API_KEY`，不输出其值；报告在 xcresult 附件中。
