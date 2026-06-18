class Detection {
  final String label;
  final double confidence;
  final List<double> box; // [x1, y1, x2, y2] normalised 0-1

  Detection({
    required this.label,
    required this.confidence,
    required this.box,
  });

  Map<String, dynamic> toJson() => {
    'label': label,
    'confidence': confidence,
    'box': box,
  };
}