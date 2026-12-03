// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// The approved CharacterScript examples (copies of CharacterScript/examples/*.charscript), embedded so the tests need no resources.

enum ScriptExamples {
    /// (file name, text) in ordinal order of the names.
    static let all: [(name: String, text: String)] = [
        ("01-introduction.charscript", #"""
Version 1.0
' Example 1 - Introduction: load a character, show it, greet.
' Used by CharacterPack example 02 (scripts/intro.charscript).

Dim Robot As Character

Public Sub Main()
    Set Robot = LoadCharacter("robot")
    Robot.Left = 120
    Robot.Top = 80
    With Robot
        .Show
        .Play "Greet"
        .Speak "Hello! I am Robot."
        .Play "RestPose"
    End With
End Sub
"""# + "\n"),
        ("02-variables-and-strings.charscript", #"""
Version 1.0
Option Explicit
' Example 2 - Variables, conversion and string formatting.

Const Visitor As String = "Ada"
Dim Owl As Character

Public Sub Main(Optional ByVal Score As Long = 7, Optional ByVal Total As Long = 10)
    Dim percent As Double
    Dim message As String

    Set Owl = LoadCharacter("owl")
    Owl.Show

    percent = Score / Total * 100              ' Double: 70
    message = "Well done, " & UCase$(Visitor) & "!"
    Owl.Speak message

    ' & converts numbers with CStr; Str$ keeps the sign position (" 7").
    Owl.Speak "You solved " & Score & " of " & Total & " tasks (" & Round(percent, 1) & " %)."
    Owl.Speak "Score with Str$: [" & Str$(Score) & "]"

    ' Assigning a Double to a Long rounds half to even (VB6): 2.5 -> 2, 3.5 -> 4.
    Dim stars As Long
    stars = percent / 28                        ' 2.5 -> 2
    Owl.Speak "You earned " & stars & " stars."

    ' Strings count Unicode scalar values.
    Dim greeting As String
    greeting = "Ahoj, " & Chr$(&H1F600)
    Owl.Speak greeting & " (" & Len(greeting) & " characters)"
    Owl.Speak "Your name starts with " & Left$(Visitor, 1) & " and has " & Len(Visitor) & " letters."
End Sub
"""# + "\n"),
        ("03-conditional-animation.charscript", #"""
Version 1.0
' Example 3 - Choosing animations with If and Select Case.

Dim Fox As Character

Public Sub Main(Optional ByVal Answer As Long = 42)
    Set Fox = LoadCharacter("fox")
    Fox.Show

    If Answer = 42 Then
        Fox.Play "Congratulate"
        Fox.Speak "Exactly right!"
    ElseIf Answer > 30 And Answer < 50 Then
        Fox.Play "Think"
        Fox.Speak "Close, but not quite."
    Else
        Fox.Play "Sad"
    End If

    Select Case Answer Mod 10
        Case 0
            Fox.Speak "A round number."
        Case 1, 3, 5, 7, 9
            Fox.Speak "An odd number."
        Case Is >= 6
            Fox.Speak "An even number above five in the last digit."
        Case Else
            Fox.Speak "A small even last digit."
    End Select

    If Fox.Visible Then Fox.Play "Wave" Else Fox.Show
End Sub
"""# + "\n"),
        ("04-repeats.charscript", #"""
Version 1.0
' Example 4 - Repeating with For...Next, Do...Loop and While...Wend.

Dim Owl As Character

Public Sub Main()
    Dim i As Long
    Dim x As Double

    Set Owl = LoadCharacter("owl")
    Owl.Show

    For i = 1 To 3
        Owl.Play "Blink"
    Next i

    ' Walk across the screen in steps of 80 units.
    For x = 100 To 420 Step 80
        Owl.MoveTo x, 200
    Next x

    ' Count down.
    i = 3
    Do While i > 0
        Owl.Speak CStr(i)
        i = i - 1
    Loop

    ' Wait until a random number is high enough (at most 10 attempts).
    Dim roll As Long
    Dim attempts As Long
    Randomize 2024
    Do
        roll = Int(Rnd * 6) + 1
        attempts = attempts + 1
        If roll = 6 Then Exit Do
    Loop Until attempts = 10
    Owl.Speak "I rolled " & roll & " after " & attempts & " attempts."

    While Owl.Left > 100
        Owl.Left = Owl.Left - 40
        Owl.Wait 50
    Wend
End Sub
"""# + "\n"),
        ("05-procedures.charscript", #"""
Version 1.0
' Example 5 - Procedures with parameters.
' Used by CharacterPack example 03 (scripts/introductions.charscript).

Dim Ada As Character
Dim Bit As Character

Public Sub Main()
    Set Ada = LoadCharacter("ada")
    Set Bit = LoadCharacter("bit")
    Ada.Left = 100: Ada.Top = 200
    Bit.Left = 400: Bit.Top = 200

    Introduce Ada, "Ada", "I like algorithms."
    Introduce Bit, "Bit", "I am the smallest piece of data."
    Call Bow(Bit, 2)
End Sub

Sub Introduce(Who As Character, Name As String, Optional Detail As String = "")
    Who.Show
    Who.Play "Greet"
    Who.Speak "Hello, my name is " & Name & "."
    If Len(Detail) > 0 Then Who.Speak Detail
End Sub

Sub Bow(Who As Character, ByVal Times As Long)
    Do While Times > 0
        Who.Play "Bow"
        Times = Times - 1          ' a ByVal parameter is a writable copy
    Loop
End Sub
"""# + "\n"),
        ("06-functions.charscript", #"""
Version 1.0
' Example 6 - Functions returning values, recursion and arrays.

Dim Owl As Character

Public Sub Main()
    Dim names(1 To 3) As String
    Dim i As Long

    Set Owl = LoadCharacter("owl")
    Owl.Show

    names(1) = "Ada": names(2) = "Grace": names(3) = "Alan"
    For i = LBound(names) To UBound(names)
        Owl.Speak Greeting(names(i), i)
    Next i

    Owl.Speak "5! = " & Factorial(5)
    Owl.Speak "The middle of the screen is at " & Midpoint(0, 640) & "."
    Owl.MoveTo Midpoint(0, 640) - Owl.Width / 2, 150
End Sub

Function Greeting(Name As String, Position As Long) As String
    If Position = 1 Then
        Greeting = "First, welcome " & Name & "!"
    Else
        Greeting = "And welcome " & Name & ", number " & Position & "."
    End If
End Function

Function Factorial(N As Long) As Long
    If N <= 1 Then
        Factorial = 1
    Else
        Factorial = N * Factorial(N - 1)
    End If
End Function

Function Midpoint(A As Double, B As Double) As Double
    Midpoint = (A + B) / 2
End Function
"""# + "\n"),
        ("07-dialogue.charscript", #"""
Version 1.0
' Example 7 - A dialogue between two characters. Each line starts when the previous one has finished.
' Used by CharacterPack example 03 (scripts/sorting-dialogue.charscript).

Dim Ada As Character
Dim Bit As Character

Public Sub Main()
    Set Ada = LoadCharacter("ada")
    Set Bit = LoadCharacter("bit")
    Ada.Left = 80: Ada.Top = 220
    Bit.Left = 420: Bit.Top = 220
    Ada.Show
    Bit.Show

    Say Ada, "Bit, how would you sort five cards?"
    Bit.GestureAt Ada.Left, Ada.Top
    Say Bit, "I would take the smallest card and put it first."
    Say Ada, "And then?"
    Say Bit, "Then I repeat it with the cards that are left."
    Ada.Play "Congratulate"
    Say Ada, "That is called selection sort."
End Sub

Sub Say(Who As Character, Line As String)
    Who.Play "Explain"
    Who.Speak Line
End Sub
"""# + "\n"),
        ("08-parallel.charscript", #"""
Version 1.0
' Example 8 - Two characters acting at the same time.

Dim Owl As Character
Dim Fox As Character

Public Sub Main()
    Set Owl = LoadCharacter("owl")
    Set Fox = LoadCharacter("fox")
    Owl.Left = 60: Owl.Top = 200
    Fox.Left = 500: Fox.Top = 200

    ' Both appear at the same time; the block ends when both have finished.
    Parallel
    Branch
        Owl.Show
        Owl.Speak "Fox, let us meet in the middle."
    Branch
        Fox.Show
        Fox.Play "Listen"
    End Parallel

    Parallel
    Branch
        Owl.MoveTo 220, 200
    Branch
        Fox.MoveTo 340, 200
    End Parallel

    ' Fox keeps dancing (a looping animation) until Owl has finished talking.
    Parallel Any
    Branch
        Owl.Speak "Here we are. Fox is so happy that it cannot stop dancing."
        Owl.Play "Laugh"
    Branch
        Fox.Play "Dance"
    End Parallel

    Fox.Speak "Phew."
End Sub
"""# + "\n"),
        ("09-host-capabilities.charscript", #"""
Version 1.0
' Example 9 - Calling members of a host object.
' The host registers the interface CodeEditor (CharacterScript.md section 10.2) and binds an object as "editor".

Dim Guide As Character
Dim Editor As CodeEditor

Public Sub Main()
    Set Guide = HostCharacter("guide")       ' owned by the host application
    Set Editor = HostObject("editor")

    Dim lines As Long
    lines = Editor.LineCount()
    Guide.Speak "Your program has " & lines & " lines."

    If lines > 0 Then
        Editor.HighlightLine 1
        Guide.GestureAt 0, 0
        Guide.Speak "Everything starts at line 1."
    End If

    ' ShowHint is optional in the interface: an editor without it raises error 438.
    On Error Resume Next
    Editor.ShowHint "Press F5 to run the program.", Seconds:=8
    If Err.Number = 438 Then Guide.Speak "Press F5 to run the program."
    On Error GoTo 0

    Editor.ReadOnly = False
End Sub
"""# + "\n"),
        ("10-character-events.charscript", #"""
Version 1.0
' Example 10 - Handling character events. Main returns; the handlers run whenever the user clicks.

Dim WithEvents Owl As Character
Dim Clicks As Long

Public Sub Main()
    Set Owl = LoadCharacter("owl")
    Owl.Show
    Owl.Speak "Click me!"
End Sub

Private Sub Owl_Click()
    Clicks = Clicks + 1
    Select Case Clicks
        Case 1
            Owl.Play "Surprised"
            Owl.Speak "Oh, hello!"
        Case 2 To 4
            Owl.Play "Laugh"
        Case Else
            Owl.Speak "That is enough clicking for today."
            Owl.Hide
    End Select
End Sub

Private Sub Owl_DoubleClick()
    Owl.Play "Wave"
    Owl.Speak "You found my secret: double click!"
End Sub
"""# + "\n"),
        ("11-waiting-for-host-event.charscript", #"""
Version 1.0
' Example 11 - Waiting for a host event. An event that arrives before the script waits is kept in the queue.

Dim Guide As Character
Dim WithEvents Editor As CodeEditor
Event Finished(ByVal Tries As Long)

Public Sub Main()
    Dim success As Boolean
    Dim attempts As Long

    Set Guide = HostCharacter("guide")
    Set Editor = HostObject("editor")

    Guide.Speak "Run your program when you are ready."
    Do
        Wait For Editor.RunFinished(success)
        attempts = attempts + 1
        If Not success Then
            Guide.Play "Think"
            Guide.Speak "Not yet. Read the error message and try again."
        End If
    Loop Until success Or attempts = 5

    If success Then
        Guide.Play "Congratulate"
        Guide.Speak "It works!"
    End If
    RaiseEvent Finished(attempts)
End Sub
"""# + "\n"),
        ("12-cancellation-and-errors.charscript", #"""
Version 1.0
' Example 12 - Scoped cancellation, timeouts and error handling.

Dim Owl As Character
Dim WithEvents Editor As CodeEditor
Event Stopped(ByVal Number As Long, ByVal Description As String)

Public Sub Main()
    On Error GoTo Failed
    Set Owl = LoadCharacter("owl")
    Set Editor = HostObject("editor")
    Owl.Show

    ' Talk until the user starts typing; typing cancels the rest of the explanation.
    Parallel Any
    Branch
        Owl.Speak "A loop repeats statements."
        Owl.Speak "For...Next counts, Do...Loop repeats while a condition holds."
        Owl.Speak "Try to write one yourself."
    Branch
        Wait For Editor.TextChanged
    End Parallel

    ' Wait for a run, but at most 30 seconds.
    Dim finished As Boolean
    Dim success As Boolean
    Parallel Any
    Branch
        Wait For Editor.RunFinished(success)
        finished = True
    Branch
        Sleep 30000
    End Parallel
    If Not finished Then Owl.Speak "Take your time. Run it whenever you like."

    ' A non-critical step: an older character may lack the animation.
    On Error Resume Next
    Owl.Play "Applause"
    If Err.Number <> 0 Then Owl.Play "Congratulate"
    On Error GoTo Failed

    Owl.Speak "See you next time."
    Exit Sub

Failed:
    ' Request failures, host failures and run-time errors arrive here; cancellation does not.
    RaiseEvent Stopped(Err.Number, Err.Description)
End Sub
"""# + "\n"),
        ("13-educational-assistant.charscript", #"""
Version 1.0
' Example 13 - An educational assistant in a programming application.
' Used by CharacterPack example 04 (scripts/lesson.charscript). The host binds its editor as "editor"
' (interface CodeEditor) and calls the entry points Lesson and Repeat.

Dim Tutor As Character
Dim WithEvents Editor As CodeEditor
Dim CurrentStep As Long
Event StepCompleted(ByVal StepNumber As Long)

Public Sub Lesson()
    Set Tutor = LoadCharacter("tutor")
    Set Editor = HostObject("editor")
    Tutor.Left = 520: Tutor.Top = 40
    Tutor.Show
    Tutor.Speak "Today we write our first loop.", Audio:=LoadResource("intro-audio")
    CurrentStep = 1
    Explain CurrentStep
End Sub

Public Sub Repeat()
    If CurrentStep > 0 Then Explain CurrentStep
End Sub

Sub Explain(ByVal StepNumber As Long)
    Select Case StepNumber
        Case 1
            Editor.HighlightLine 1
            Tutor.GestureAt 0, 40
            Tutor.Speak "Type: For i = 1 To 3", Audio:=LoadResource("step1-audio")
        Case 2
            Editor.HighlightLine 2
            Tutor.Speak "Inside the loop, write what should repeat.", Audio:=LoadResource("step2-audio")
        Case 3
            Editor.HighlightLine 3
            Tutor.Speak "Close the loop with Next i, then run the program.", Audio:=LoadResource("step3-audio")
    End Select
End Sub

Private Sub Editor_RunFinished(ByVal Success As Boolean)
    If CurrentStep = 0 Then Exit Sub
    If Success Then
        Tutor.Play "Congratulate"
        RaiseEvent StepCompleted(CurrentStep)
        If CurrentStep < 3 Then
            CurrentStep = CurrentStep + 1
            Explain CurrentStep
        Else
            Tutor.Speak "You wrote your first loop. Well done!"
            CurrentStep = 0
        End If
    Else
        Tutor.Play "Think"
        Tutor.Speak "Something is not right yet. Look at the highlighted line."
    End If
End Sub

Private Sub Editor_LineChanged(ByVal Line As Long)
    If Tutor Is Nothing Then Exit Sub
    Tutor.GestureAt 0, Line * 18          ' point at the line being edited
End Sub
"""# + "\n"),
        ("14-pack-resources.charscript", #"""
Version 1.0
' Example 14 - Using CharacterPack resources.
' Used by CharacterPack example 05 (scripts/en|cs|de/welcome.charscript). The pack selects the language
' variant of every resource; the script refers only to ids.

Dim Owl As Character
Dim Fox As Character
Dim Bear As Character

Public Sub Main()
    Dim welcome As Resource
    Dim greetingText As String

    Set Owl = LoadCharacter("owl")
    Set Fox = LoadCharacter("fox")
    Set Bear = LoadCharacter("bear")
    Set welcome = LoadResource("welcome-audio")       ' audio/mpeg recorded speech with a declared duration
    greetingText = LoadResString("welcome-text")      ' text/plain, the words of the recording

    PlaceAndShow Owl, 80
    PlaceAndShow Fox, 300
    PlaceAndShow Bear, 520

    Owl.Speak greetingText, Audio:=welcome
    Parallel
    Branch
        Fox.Play "Wave"
    Branch
        Bear.Play "Wave"
    End Parallel
End Sub

Sub PlaceAndShow(Who As Character, X As Double)
    Who.Left = X
    Who.Top = 240
    Who.Show
End Sub
"""# + "\n"),
        ("15-numeric-types.charscript", #"""
Version 1.0
' Example 15 - Byte, Integer, Single and Double values, conversions and overflow (CharacterScript.md §6).

Dim Owl As Character

Public Sub Main()
    Dim lives As Byte
    Dim score As Integer
    Dim ratio As Single
    Dim exact As Double
    Dim total As Long

    Set Owl = LoadCharacter("owl")
    Owl.Show

    lives = 3
    score = 250 * 4                 ' Integer * Integer is Integer: 1000
    ratio = score / 3               ' two integers divide in Double; the result is stored as the nearest Single
    exact = score / 3
    Owl.Speak "As a Single: " & ratio & ". As a Double: " & exact & "."
    ' Single shows 7 significant digits (333.3333), Double 15 (333.333333333333).

    total = CLng(score) * 100       ' widen first: Integer * Integer would overflow at 100000
    Owl.Speak "The total is " & total & "."

    On Error Resume Next
    score = score * 100             ' Integer overflow: error 6, and score keeps 1000
    If Err.Number = 6 Then Owl.Speak "That number does not fit in an Integer."
    On Error GoTo 0

    lives = lives - 1               ' Byte - Integer is Integer (2), stored back into the Byte
    Owl.Speak "Lives left: " & lives & ". CInt rounds halves to even: " & CInt(2.5) & " and " & CInt(3.5) & "."
End Sub
"""# + "\n"),
        ("16-byref-procedures.charscript", #"""
Version 1.0
' Example 16 - ByRef (the default) and ByVal parameters (CharacterScript.md §7.4). Uses the built-in Pi (decision D-16).

Dim Owl As Character

Public Sub Main()
    Dim a As Long
    Dim b As Long
    Dim x As Double
    Dim y As Double

    Set Owl = LoadCharacter("owl")
    Owl.Left = 100: Owl.Top = 100
    Owl.Show

    a = 1: b = 2
    Swap a, b                       ' ByRef: now a = 2 and b = 1
    Owl.Speak "After Swap: " & a & " and " & b & "."
    Swap (a), b                     ' (a) is a temporary copy: only b changes, so a = 2 and b = 2
    Owl.Speak "With parentheses: " & a & " and " & b & "."

    x = Owl.Left: y = Owl.Top
    NextPoint x, y, 45              ' x and y are updated through their references
    Owl.MoveTo x, y

    Owl.Speak "Doubled: " & Doubled(a) & ". The original is still " & a & "."
End Sub

Private Sub Swap(First As Long, Second As Long)
    Dim t As Long
    t = First: First = Second: Second = t
End Sub

Private Sub NextPoint(X As Double, Y As Double, ByVal Degrees As Double)
    Const StepLength As Double = 80
    X = X + StepLength * Cos(Degrees * Pi / 180)
    Y = Y + StepLength * Sin(Degrees * Pi / 180)
End Sub

Private Function Doubled(ByVal N As Long) As Long
    N = N * 2                       ' ByVal: a writable local copy
    Doubled = N
End Function
"""# + "\n"),
        ("17-arrays.charscript", #"""
Version 1.0
' Example 17 - Multidimensional arrays, ReDim Preserve, Erase and array parameters (CharacterScript.md §5.2).

Dim Owl As Character
Dim Board(1 To 3, 1 To 3) As String       ' a fixed-size board
Dim Visited() As String                    ' a dynamic list that grows

Public Sub Main()
    Dim row As Integer
    Dim col As Integer

    Set Owl = LoadCharacter("owl")
    Owl.Show

    For row = 1 To 3
        For col = 1 To 3
            Board(row, col) = "."
        Next col
    Next row
    Board(2, 2) = "X"
    Owl.Speak "The board has " & (UBound(Board, 1) - LBound(Board, 1) + 1) * (UBound(Board, 2) - LBound(Board, 2) + 1) & " squares."
    Owl.Speak "The middle square holds " & Board(2, 2) & "."

    Remember "kitchen"
    Remember "garden"
    Remember "library"
    Owl.Speak "I visited " & CountItems(Visited) & " places. The last was the " & Visited(UBound(Visited)) & "."

    Erase Board                    ' fixed-size: every square is "" again
    Erase Visited                  ' dynamic: no storage any more
    Owl.Speak "Now I remember " & CountItems(Visited) & " places."
End Sub

Private Sub Remember(ByVal Place As String)
    Dim n As Long
    n = CountItems(Visited)
    ReDim Preserve Visited(0 To n)  ' keeps the old elements; on an empty array it is a plain ReDim
    Visited(n) = Place
End Sub

Private Function CountItems(Items() As String) As Long
    On Error GoTo NoStorage
    CountItems = UBound(Items) - LBound(Items) + 1
    Exit Function
NoStorage:
    CountItems = 0                  ' UBound of an array without storage is error 9 (VB6)
End Function
"""# + "\n"),
        ("18-movement-path.charscript", #"""
Version 1.0
' Example 18 - A circular flight path from Sin, Cos and the built-in Pi (D-16); Parallel Any ends the flight on a click.

Dim WithEvents Bee As Character
Dim PathX(0 To 11) As Double
Dim PathY(0 To 11) As Double

Public Sub Main()
    Dim i As Integer
    Dim angle As Double

    Set Bee = LoadCharacter("bee")
    For i = 0 To 11
        angle = 2 * Pi * i / 12
        PathX(i) = 300 + 150 * Cos(angle)
        PathY(i) = 200 + 100 * Sin(angle)
    Next i
    Bee.Left = PathX(0): Bee.Top = PathY(0)
    Bee.Show
    Bee.Speak "Click me when you want me to land."

    Parallel Any
    Branch
        FlyRound 3
    Branch
        Wait For Bee.Click          ' a click that arrived earlier is not lost: it is already queued
    End Parallel

    Bee.Play "Land"
End Sub

Private Sub FlyRound(ByVal Laps As Integer)
    Dim lap As Integer
    Dim i As Integer
    For lap = 1 To Laps
        For i = 1 To 12
            Bee.MoveTo PathX(i Mod 12), PathY(i Mod 12)
        Next i
    Next lap
End Sub
"""# + "\n"),
    ]
}
