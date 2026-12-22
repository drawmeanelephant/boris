# Fixture corpus

The root fixture corpus supplies inputs to parser, scanner, pipeline, RAG,
and llms tests. Publication conformance also exercises the invalid tree at
the CLI boundary. The [llms output](expected/valid/llms.txt)
and [RAG relations](expected/rag/graph/relations.md) are independent goldens.
See [contracts](../docs/contracts/) for supported behavior.
