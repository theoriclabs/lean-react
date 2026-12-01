import LeanJS

namespace Corpus
structure Ticket where
  title : String
  priority : Nat
  approved : True

inductive Status where
  | waiting
  | active (owner : String) (weight : Nat)
  | done (count : Nat)

class Score (α : Type) where
  score : α → Nat

structure Service (α : Type) where
  fetch : Nat → α
  score : α → Nat
  adjust : Nat → Nat

def twice (f : α → α) (x : α) : α := f (f x)
def capture (base : Nat) : Nat → Nat := fun x => base + x * 2
def useCapture (base x : Nat) : Nat := twice (capture base) x

def equalityDecision (left right : Nat) : Decidable (left = right) := inferInstance
def branchDecision {p : Prop} [Decidable p] : Nat := if p then 7 else 11

def runService (service : Service α) (key : Nat) : Nat :=
  service.adjust (service.score (service.fetch key))

def serviceA : Service Ticket :=
  { fetch := fun n => ⟨"ticket", n + 1, trivial⟩, score := Ticket.priority, adjust := fun n => n * 2 }
def serviceB (bias : Nat) : Service Nat :=
  { fetch := fun n => n * 3, score := fun n => n + bias, adjust := fun n => n - 1 }

def services (key : Nat) : Nat := runService serviceA key + runService (serviceB 7) key

def genericScore [Score α] (x : α) : Nat := Score.score x + 5
instance : Score Ticket := ⟨fun t => t.priority * 3⟩
def ticketScore (n : Nat) := genericScore (Ticket.mk "score" n trivial)

def updateTicket (t : Ticket) (delta : Nat) : Ticket := {t with priority := t.priority + delta}
def titleCheck (t : Ticket) : Option String :=
  if t.title.length > 4 then some (t.title ++ "!") else none

def statusScore : Status → Nat
  | .waiting => 0
  | .active owner weight => owner.length + weight
  | .done count => count * 10

def sum : List Nat → Nat
  | [] => 0
  | x :: xs => x + sum xs

def mapCaptured (bias : Nat) (xs : List Nat) : List Nat := xs.map (fun x => x + bias)

/-- Build a List from a host Array, then exercise the iterative List builtins. -/
def listLarge (xs : Array Nat) : Nat :=
  let ys := xs.toList
  let len := ys.length
  let summed := ys.foldl (fun acc x => acc + x) 0
  let mapped := (ys.map (fun x => x + 1)).foldl (fun acc x => acc + x) 0
  let flat := (ys.flatMap (fun x => [x, x])).length
  let appended := (ys ++ [0]).length
  let filtered := (ys.filter (fun x => x % 2 == 0)).length
  let rev := match ys.reverse with
    | [] => 0
    | x :: _ => x
  len + summed + mapped + flat + appended + filtered + rev

/-- Slice a host Array's List with the iterative builtins; safe at 12,000 elements. -/
def listSlices (xs : Array Nat) (n : Nat) : Nat :=
  let ys := xs.toList
  let (front, back) := ys.splitAt n
  (ys.take n).length + (ys.drop n).length * 2 + front.length * 3 + back.length * 4
    + (ys.zip back).length + ys.zipIdx.length + ys.foldr (fun x acc => acc + x) 0
    + ys.getLast?.getD 0 + (if ys.all (· < n + 20000) then 1 else 0)

/-- Every iterative List builtin, combined for parity on random inputs. -/
def listOps (xs : List Nat) (n : Nat) : List Nat :=
  let (front, back) := xs.splitAt n
  let pairs := (xs.zip (xs.drop 1)).map fun (a, b) => a * 31 + b
  let indexed := xs.zipIdx.map fun (x, i) => x + i
  xs.take n ++ xs.drop n ++ [front.length, back.length] ++ pairs
    ++ xs.zipWith (fun a b => a + b) xs.reverse ++ indexed
    ++ List.replicate (n % 4) 7 ++ List.range (n % 6) ++ List.range' n (n % 3) 2
    ++ [xs.foldr (fun x acc => acc * 3 + x) 1, xs.getLast?.getD 999,
      if xs.all (· < 50) then 1 else 0, if xs.any (· > 90) then 1 else 0]
    ++ xs.mergeSort ++ xs.mergeSort (fun a b => a % 10 ≤ b % 10)

/-- `List.mergeSort` on a large list: stable (by tens), first, last and a positional digest. -/
def sortLarge (xs : Array Nat) : Nat :=
  let sorted := xs.toList.mergeSort (fun a b => a / 10 ≤ b / 10)
  sorted.length + (sorted.head?.getD 0) * 7 + (sorted.getLast?.getD 0) * 11
    + (sorted.zipIdx.foldl (fun acc (x, i) => (acc * 31 + x * (i + 1)) % 1000000007) 0)

/-- `Array.range` and `Array.ofFn` at sizes where element-by-element copying would be quadratic. -/
def rangeLarge (n : Nat) : Nat :=
  (Array.range n).foldl (· + ·) 0 + (Array.ofFn (n := n) fun i => i.val * 2).foldl (· + ·) 0

/-- The Array counterparts, combined for parity on random inputs. -/
def arrayOps (xs : Array Nat) (i n : Nat) : Array Nat :=
  let found := (xs.findIdx? (· > n)).getD 777
  let folded := xs.foldr (fun x acc => acc * 3 + x) 1
  let erased := if h : i < xs.size then xs.eraseIdx i h else xs.eraseIdxIfInBounds n
  let inserted := xs.insertIdx! (i % (xs.size + 1)) n
  xs.extract i n ++ xs.take n ++ xs.zipWith (fun a b => a * 2 + b) (xs.drop 1)
    ++ Array.range (n % 7) ++ Array.ofFn (n := i % 5) (fun j => j.val * 3 + n)
    ++ #[found, folded] ++ erased ++ inserted ++ (xs.zip erased).map fun (a, b) => a + b

/-- Every scalar-indexed string builtin, combined for parity on random inputs. -/
def scalarOps (s : String) (n k : Nat) : String :=
  let sum := s.foldlScalars (fun acc c => acc + c.toNat) 0
  let copy := String.ofScalars (s.foldlScalars (fun acc c => acc.push c) #[])
  String.intercalate "|" [s.takeScalars n, s.dropScalars n, s.extractScalars n k,
    toString s.scalarLength, toString sum, copy]

def scalarDrop (s : String) (n : Nat) : String := s.dropScalars n

private def showList (xs : List String) : String := "[" ++ ",".intercalate xs ++ "]"
private def showOption (display : α → String) : Option α → String
  | none => "none"
  | some value => "some " ++ display value
private def showBool (b : Bool) : String := if b then "t" else "f"

/-- The substituted core Char/String functions (including `utf8ByteSize` and `contains` with a
`String` pattern), the portable String helpers and the number formatting, combined for parity on
random inputs. -/
def textOps (s : String) (n k : Nat) : String :=
  let chars := s.toList
  let classes := chars.map fun c =>
    (if c.isDigit then 1 else 0) + (if c.isAlpha then 2 else 0) + (if c.isUpper then 4 else 0) +
    (if c.isLower then 8 else 0) + (if c.isAlphanum then 16 else 0) + (if c.isHexDigit then 32 else 0)
  let sep := s.extractScalars n 2
  let tail := s.dropScalars n
  "|".intercalate [
    showList (classes.map toString), s.toUpper, s.toLower,
    String.ofList (chars.map Char.toUpper), String.ofList (chars.map Char.toLower),
    showList (s.splitOn ","), showList (s.splitOn sep),
    showOption toString s.toNat?, showOption toString s.toInt?,
    showOption toString tail.toNat?, showOption toString tail.toInt?,
    showBool s.isNat, showBool tail.isInt, showBool (s.hasPrefix sep), showBool (s.hasSuffix sep),
    s.replaceAll sep "<>", s.replaceAll "" ".", s.trimWhitespace,
    showList s.splitLines, showList s.splitWords,
    (n * 1000003 + k).formatGrouped, (Int.ofNat k - Int.ofNat n * 1000).formatGrouped " ",
    Nat.formatRatio (n * 1000 + k) (k + 1) (n % 4), Nat.formatPercent n (k + 1) (k % 3),
    showList (((chars.map Char.toNat).insertSorted (· ≤ ·) 50).map toString),
    toString s.utf8ByteSize, showBool (s.contains sep), showBool (s.contains ","), showBool (tail.contains "")]

-- Exact signed formatting, including rounding and values beyond JavaScript's safe integer range.
#guard Int.formatRatio (-1) 8 2 == "-0.13"
#guard Int.formatRatio 1 (-8) 2 == "-0.13"
#guard Int.formatRatio (-1) (-8) 2 == "0.13"
#guard Int.formatRatio (-1) 1000 2 == "0.00"
#guard Int.formatRatio 1999 1000 2 == "2.00"
#guard Int.formatRatio 1 0 2 == "—"
#guard Int.formatSignedPercent (-43) 1000 1 == "-4.3%"
#guard Int.formatSignedPercent 18 1000 1 == "+1.8%"
#guard Int.formatSignedPercent (-1) 100000 1 == "0.0%"
#guard Int.formatSignedPercent 1 0 1 == "—"
#guard Int.formatFixed 2650 3 " μs" == "2.650 μs"
#guard Int.formatFixed (-3) 4 == "-0.0003"
#guard Int.formatFixed 18 1 "%" true == "+1.8%"
#guard Int.formatFixed 0 2 "%" true == "0.00%"
#guard Int.formatFixed (-9223372036854775808) 3 == "-9223372036854775.808"

/-- Words and lines of a long text, without stack growth. -/
def textLarge (s : String) : Nat :=
  s.splitWords.length + s.splitLines.length * 3 + s.toUpper.length + (s.replaceAll "a" "bb").length
    + s.trimWhitespace.length + (s.splitOn " ").length + ((s.toList.map Char.toNat).insertSorted (· ≤ ·) 64).length

-- The portable helpers agree with the core Slice-based functions they stand in for.
private def coreSamples : List String :=
  ["", "\n", "a", "a\n", "a\r\n", "a\r", "a\r\nb\rc\n\nd", " \t x y \r\n", "😀\n😀", "\n\n", "ab", "b"]
#guard coreSamples.all fun s => s.splitLines == s.lines.toList.map (·.toString)
#guard coreSamples.all fun s => s.trimWhitespace == s.trimAscii.toString
#guard coreSamples.all fun s => coreSamples.all fun p =>
  s.hasPrefix p == s.startsWith p && s.hasSuffix p == s.endsWith p && s.replaceAll p "<>" == s.replace p "<>"
#guard coreSamples.all fun s => s.splitWords == ((s.split Char.isWhitespace).toList.map (·.toString)).filter (!·.isEmpty)

/-- Accumulator recursion: every self call is a tail call, so LeanJS emits a loop. -/
def sumAcc : List Nat → Nat → Nat
  | [], acc => acc
  | x :: xs, acc => sumAcc xs (acc + x)

/-- A `Nat` countdown in the same shape. -/
def countLoop : Nat → Nat → Nat
  | 0, acc => acc
  | n+1, acc => countLoop n (acc + n)

/-- The tail call sits behind a join point produced for the conditional argument. -/
def sumEven : List Nat → Nat → Nat
  | [], acc => acc
  | x :: xs, acc => sumEven xs (if x % 2 == 0 then acc + x else acc)

/-- A `where` local compiles as its own loop. -/
def sumWhere (xs : List Nat) : Nat := go xs 0 where
  go : List Nat → Nat → Nat
  | [], acc => acc
  | x :: xs, acc => go xs (acc + x)

def fibonacci : Nat → Nat
  | 0 => 0
  | 1 => 1
  | n+2 => fibonacci n + fibonacci (n+1)

def countdown (n : Nat) : Nat :=
  if n = 0 then 0 else n + countdown (n-1)
termination_by n

def natural (a b : Nat) : Nat := (a * a + b) / 3 + a % (b+1) + (b-a)
def signed (a b : Int) : Int := (a * 3 - b) / b + a % b

def text (s : String) := s ++ ":" ++ toString s.length
def chars (s : String) := String.ofList s.toList.reverse

def arrayWork (xs : Array Nat) (bias : Nat) := (xs.map (fun x => x + bias)).push bias
def arrayFold (xs : Array Nat) (start stop : Nat) : Nat :=
  xs.foldl (fun acc x => acc * 10 + x) 7 start stop

def arrayFilter (xs : Array Nat) (minimum start stop : Nat) : Array Nat :=
  xs.filter (fun x => x > minimum) start stop

def arrayRead (xs : Array Nat) (i : Nat) := xs[i]?.getD 777
def arraySet (xs : Array Nat) (i x : Nat) := xs.set! i x

def scan [Monad m] (visit : Nat → m Nat) (xs : Array Nat) : m Nat := do
  let mut result := 0
  for x in xs do
    if x == 0 then break
    if x == 1 then continue
    result := result + (← visit x)
  return result

def scanId (visit : Nat → Nat) (xs : Array Nat) : Nat := scan (m := Id) visit xs
def scanExcept (xs : Array Nat) : Except String Nat :=
  scan (fun x => if x > 8 then .error s!"too big: {x}" else .ok (x * 2)) xs

def arrayFoldM (xs : Array Nat) (start stop : Nat) : Option Nat :=
  xs.foldlM (fun acc x => if x == 0 then none else some (acc * 10 + x)) 7 start stop

def arrayFind (visit : Nat → Bool) (xs : Array Nat) : Option Nat := xs.find? visit

def nativeReference (offset : Nat) (f : Nat → Nat) (x : Nat) := f x + offset
def viaIntrinsic (offset x : Nat) := nativeReference offset (fun y => y * 2) x

def genericProgram [Monad m] (fetch : Nat → m Nat) (adjust : Nat → m Nat) (key : Nat) : m Nat := do
  let a ← fetch key
  let b ← adjust a
  pure (b + 1)

def programId (key : Nat) : Nat :=
  genericProgram (m := Id) (fun x => x * 3) (fun x => x - 1) key

def programOption (key : Nat) : Option Nat :=
  genericProgram (fun x => if x > 5 then some (x * 3) else none) (fun x => some (x - 1)) key

def classifyText (a b : String) : Nat :=
  if a == b then 0 else if a < b then 1 else 2

def integerParts (i : Int) : Nat :=
  match i with
  | .ofNat n => n * 2
  | .negSucc n => n * 2 + 1

def nestedOption (x : Option (Option Nat)) : Nat :=
  match x with
  | none => 1
  | some none => 2
  | some (some n) => n + 3

def bindFirst (f : Nat → Nat → Nat) (x : Nat) : Nat → Nat := f x

def observation : String :=
  String.intercalate "|" [
    toString (natural 123456789012345678901234567890 17),
    toString (signed (-123456789012345678901234567890) 7),
    text "A😀é中", toString (useCapture 7 4), toString (services 8),
    toString (ticketScore 11), toString (statusScore (.active "😀a" 6)),
    toString (sum (mapCaptured 4 [1,2,3])), toString (fibonacci 12),
    toString (countdown 20)]

end Corpus
