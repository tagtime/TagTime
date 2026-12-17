#!/bin/bash
# Quals for sound/blip.wav, the ping sound, which ends in 0.3 s of digital
# silence. Why: on a MacBook's built-in speakers with Siri's "Listen for" on,
# each ping makes Siri start its own audio device on the speaker. In every
# double blip reported in Dec 2026, that device started no earlier than 22 ms
# before afplay's stream ended; in every blip heard without a double, it
# started 144 ms or more before the end. Trailing silence lengthens the
# stream without delaying the blip. The latest Siri start in ~100 logged
# sounds was 270 ms after the end of the unpadded stream, so 0.3 s is the
# least padding that puts every logged case ahead of the earliest double, with
# no margin. That this cures the double is a hypothesis; if doubles persist,
# check the unified log before lengthening the silence. The unpadded 1995
# original is in git history.
# Replicata = the file checked (sound/blip.wav, or the file given as an
# argument, so mutants can be checked); expectata = asserted below;
# resultata = printed on failure.

cd "$(dirname "$0")/.." || exit 1
PADMS=300  # least trailing silence, in ms

perl -e '
  my ($f, $padms) = @ARGV;
  sub fail { print "FAIL: $f: @_\n"; exit 1 }
  open(my $h, "<:raw", $f) or fail("cannot open: $!");
  my $b = do { local $/; <$h> };
  close $h;
  substr($b, 0, 4) eq "RIFF" && substr($b, 8, 4) eq "WAVE" or fail("not RIFF/WAVE");
  unpack("V", substr($b, 4, 4)) == length($b) - 8
    or fail("RIFF size field != file size - 8");
  my ($i, %count, $fmt, $data) = (12);
  while ($i < length($b)) {
    $i + 8 <= length($b) or fail("truncated chunk header at byte $i");
    my ($id, $len) = unpack("a4 V", substr($b, $i, 8));
    $i + 8 + $len + ($len & 1) <= length($b) or fail("chunk \"$id\" runs past EOF");
    $count{$id}++;
    $fmt  = substr($b, $i + 8, $len) if $id eq "fmt ";
    $data = substr($b, $i + 8, $len) if $id eq "data";
    $i += 8 + $len + ($len & 1);
  }
  $count{"fmt "} == 1 && $count{"data"} == 1
    or fail("need exactly one fmt chunk and one data chunk");
  my ($tag, $ch, $rate, $byterate, $align, $bits) = unpack("v v V V v v", $fmt);
  $tag == 1 && $align == $ch * $bits / 8 && $byterate == $rate * $align
    or fail("not consistent PCM (tag $tag, align $align, byterate $byterate)");
  length($data) % $align == 0 or fail("data is not a whole number of samples");
  $data =~ /[^\0]/ or fail("data is all silence");
  $data =~ /(\0*)\z/;
  my $zeros = int(length($1) / $align) * $align;
  my $need = $byterate * $padms / 1000;
  $zeros >= $need
    or fail("trailing silence is $zeros bytes, need $need ($padms ms)");
' "${1:-sound/blip.wav}" "$PADMS" || exit 1
echo "PASS: all quals green"
