///|
/// Replace the destination entry rather than truncating its underlying file:
/// even a hard link to the source must not destroy the original PBF.
pub async fn save(input : String, output : String, text : String) -> Unit {
  if input == output ||
    (@fs.exists(output) && @fs.realpath(input) == @fs.realpath(output)) {
    println("input and output must be different files")
    @env.exit(2)
  }
  let staging = output + ".moonosm.tmp"
  let file = @fs.create(staging, allow_existing=false, permission=0o600)
  errdefer @fs.remove(staging, allow_missing=true)
  {
    defer file.close()
    file.write(@utf8.encode(text))
  }
  @fs.rename(staging, output)
}
