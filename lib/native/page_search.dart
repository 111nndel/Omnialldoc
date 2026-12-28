typedef PdfFindHit = ({int page, List<double> rect});
typedef PdfFindBatch = ({
  List<PdfFindHit> hits,
  int next,
  bool incomplete,
  bool capped,
});

/// A read-only session can search without transferring the original book again.
abstract interface class PageTextSearch {
  Future<PdfFindBatch> findText(
    int session,
    String query,
    int start,
    int limit,
  );
}

PdfFindBatch parsePageHits(Map result) {
  return (
    hits: [
      for (final item in result['hits'] as List)
        (
          page: item['page'] as int,
          rect: [for (final n in item['rect'] as List) (n as num).toDouble()],
        ),
    ],
    next: result['next'] as int,
    incomplete: result['incomplete'] == true,
    capped: result['capped'] == true,
  );
}
