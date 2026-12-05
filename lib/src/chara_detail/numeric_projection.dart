/// Independently resolved Korean readings. Missing values stay unknown in the grid.
class NumericProjection {
  const NumericProjection({this.score, this.speed, this.stamina, this.power, this.guts, this.intelligence});
  const NumericProjection.pending() : this();

  final int? score;
  final int? speed;
  final int? stamina;
  final int? power;
  final int? guts;
  final int? intelligence;

  bool get complete => [score, speed, stamina, power, guts, intelligence].every((value) => value != null);
}
