-- What programs get: the results of expressions, of programs that print, waits and handlers, and the
-- line an error is reported at. The expected values are the ones of 1.3.1. Those marked "as in Python"
-- were also checked with Python 3. A failure here means some player's program now does something else. Don't
-- change an expected value to make a test pass: ask first (AGENTS.md, Golden Rule). Run by tests/run.lua.
local T = ...
local test, eq = T.test, T.eq
local compiler = require("script.compiler")
local vm_mod = require("script.vm")

-- Runs a program for up to 60 ticks. `inputs[t]` is what is on the wires from tick t on.
local function play(source, inputs, modules)
  local prog, e = compiler.compile(source, T.resolve, { modules = modules })
  if not prog then return "compile error: " .. e .. "\n" end
  local vm, host = vm_mod.new(prog), T.make_host()
  for t = 0, 60 do
    host.now = t
    for wire, signals in pairs(inputs and inputs[t] or {}) do
      host[wire] = {}
      for name, count in pairs(signals) do
        local _, sig = T.resolve(name)
        host[wire][sig.type .. ":" .. sig.name] = count
      end
    end
    vm_mod.wake(vm, t, host)
    if vm.status == "running" then vm_mod.run(vm, host, 100000) end
    if vm.status == "halted" or vm.status == "error" then break end
  end
  local out = {}
  for i, l in ipairs(vm.log) do out[i] = l:gsub("\2", ""):gsub("%s+$", "") end -- (\2 marks the time)
  return table.concat(out, "\n") .. "\n", vm
end

local function expressions(list)
  local n = 0
  for line in list:gmatch("[^\n]+") do
    local expr, want = line:match("^(.-)  %->  (.*)$")
    eq(play("print(repr(" .. expr .. "))\n"), "[0] " .. want .. "\n", expr)
    n = n + 1
  end
  return n
end

test("results: expressions, the same as in Python", function()
  assert(expressions([===[
5 % math.inf  ->  5.0
-5 % math.inf  ->  inf
5 % -math.inf  ->  -inf
-5.5 // math.inf  ->  -1.0
math.inf % 5  ->  nan
-7 % 3  ->  2
7 % -3  ->  -2
-7 // 2  ->  -4
7 // -2  ->  -4
-6 % 3  ->  0
6 % -3  ->  0
-7.5 % 2  ->  0.5
7.5 % -2  ->  -0.5
-6.0 % 3  ->  0.0
-7.5 // 2  ->  -4.0
0.0 % -3  ->  -0.0
-0.0 + 0  ->  0.0
1 / 4  ->  0.25
7 / 7  ->  1.0
2 ** 10  ->  1024
2 ** -1  ->  0.5
2 ** 0.5  ->  1.4142135623730951
(-8) ** 3  ->  -512
-2 ** 2  ->  -4
0 ** 0  ->  1
10 ** 9  ->  1000000000
1 - -1  ->  2
~5  ->  -6
~-1  ->  0
5 & 3  ->  1
5 | 3  ->  7
5 ^ 3  ->  6
-8 >> 1  ->  -4
-1 >> 31  ->  -1
1 << 4  ->  16
5 & -2  ->  4
True + True  ->  2
not 0  ->  True
not ''  ->  True
not []  ->  True
1 and 2  ->  2
0 and 2  ->  0
0 or 3  ->  3
1 or 3  ->  1
[] or 'e'  ->  'e'
1 < 2 < 3  ->  True
1 < 3 < 2  ->  False
3 > 2 == 2  ->  True
1 == 1.0  ->  True
True == 1  ->  True
'a' < 'b'  ->  True
'a' < 'ab'  ->  True
'b' > 'abc'  ->  True
'' < 'a'  ->  True
[1, 2] < [1, 3]  ->  True
[1, 2] < [1, 2, 0]  ->  True
(2,) > (1, 5)  ->  True
[1, [2, 3]] == [1, [2, 3]]  ->  True
[1] == (1,)  ->  False
[1, 2] <= [1, 2]  ->  True
(1, 2) >= (1, 3)  ->  False
{1, 2} < {1, 2, 3}  ->  True
{1, 2} <= {1, 2}  ->  True
{1, 2} < {1, 2}  ->  False
{1, 2} > {1}  ->  True
{1, 4} <= {1, 2, 3}  ->  False
{1, 2} == {2, 1}  ->  True
{'a': 1} == {'a': 1.0}  ->  True
{'a': 1} == {'b': 1}  ->  False
None is None  ->  True
[] is []  ->  False
1 is not None  ->  True
None == 0  ->  False
3 in [1, 2, 3]  ->  True
4 not in (1, 2)  ->  True
'bc' in 'abcd'  ->  True
'' in 'a'  ->  True
'a' in {'a': 1}  ->  True
3 in range(0, 10, 3)  ->  True
4 in range(0, 10, 3)  ->  False
9 in range(0, 9, 3)  ->  False
3.0 in range(5)  ->  True
8 in range(10, 0, -2)  ->  True
10 in range(10, 0, -2)  ->  True
0 in range(10, 0, -2)  ->  False
range(10)[3]  ->  3
range(10)[-1]  ->  9
range(1, 10, 3)[2]  ->  7
range(10, 0, -3)[1]  ->  7
range(0, 10, 3)  ->  range(0, 10, 3)
range(3)  ->  range(0, 3)
range(1, 3)  ->  range(1, 3)
range(5, 5, -1)  ->  range(5, 5, -1)
len(range(0, 10, 3))  ->  4
len(range(10, 0, -3))  ->  4
len(range(0, 9, 3))  ->  3
len(range(5, 0))  ->  0
list(range(10, 0, -3))  ->  [10, 7, 4, 1]
list(range(-3, 3))  ->  [-3, -2, -1, 0, 1, 2]
[1, 2] + [3]  ->  [1, 2, 3]
[0] * 3  ->  [0, 0, 0]
3 * [1, 2]  ->  [1, 2, 1, 2, 1, 2]
[1] * -1  ->  []
3 * 'ab'  ->  'ababab'
'ab' * 2  ->  'abab'
'ab' * 0  ->  ''
2 * (1, 2)  ->  (1, 2, 1, 2)
(1,) + (2, 3)  ->  (1, 2, 3)
[1, 2, 3, 4][1:3]  ->  [2, 3]
[1, 2, 3, 4][:-1]  ->  [1, 2, 3]
[1, 2, 3, 4][-2:]  ->  [3, 4]
[1, 2, 3, 4][::-1]  ->  [4, 3, 2, 1]
[1, 2, 3, 4][::2]  ->  [1, 3]
[1, 2, 3, 4][3:0:-1]  ->  [4, 3, 2]
[1, 2, 3, 4][-100:100]  ->  [1, 2, 3, 4]
[1, 2, 3, 4][100:]  ->  []
[1, 2, 3, 4][10:0:-2]  ->  [4, 2]
'hello'[1:4]  ->  'ell'
'hello'[::-1]  ->  'olleh'
'hello'[-3:]  ->  'llo'
(1, 2, 3)[1:]  ->  (2, 3)
'hello'[-1]  ->  'o'
[1, 2, 3].index(2)  ->  1
[1, 2, 1].index(1, 1)  ->  2
[1, 2, 1].index(1, -1)  ->  2
[1, 1, 2].count(1)  ->  2
'banana'.count('an')  ->  2
'aaaa'.count('aa')  ->  2
'abc'.count('')  ->  4
'banana'.find('an')  ->  1
'banana'.find('an', 2)  ->  3
'banana'.find('an', 0, 2)  ->  -1
'banana'.find('x')  ->  -1
'banana'.find('')  ->  0
'banana'.find('a', -1)  ->  5
'banana'.index('nan')  ->  2
'a,b,,c'.split(',')  ->  ['a', 'b', '', 'c']
' a  b '.split()  ->  ['a', 'b']
'a,b,c'.split(',', 1)  ->  ['a', 'b,c']
' a  b  c'.split(None, 1)  ->  ['a', 'b  c']
''.split()  ->  []
''.split(',')  ->  ['']
'-'.join(['a', 'b'])  ->  'a-b'
''.join([])  ->  ''
'xxaxx'.strip('x')  ->  'a'
'  a '.strip()  ->  'a'
'xyaxy'.strip('yx')  ->  'a'
'aXb'.upper()  ->  'AXB'
'aXb'.lower()  ->  'axb'
'aaa'.replace('a', 'b', 2)  ->  'bba'
'aaa'.replace('aa', 'b')  ->  'ba'
'abc'.replace('', '-')  ->  '-a-b-c-'
'abc'.replace('x', 'y')  ->  'abc'
'abc'.startswith('ab')  ->  True
'abc'.startswith(('x', 'a'))  ->  True
'abc'.endswith('bc')  ->  True
'abc'.endswith('')  ->  True
{'a': 1}.get('a')  ->  1
{'a': 1}.get('b')  ->  None
{'a': 1}.get('b', 5)  ->  5
list({'a': 1, 'b': 2}.items())  ->  [('a', 1), ('b', 2)]
{'a': 1} | {'a': 2, 'b': 3}  ->  {'a': 2, 'b': 3}
{1, 2} | {3}  ->  {1, 2, 3}
{1, 2} & {2, 3}  ->  {2}
{1, 2} - {2}  ->  {1}
{1, 2} ^ {2, 3}  ->  {1, 3}
{1: 'a', 1.0: 'b'}  ->  {1: 'b'}
{True: 'a', 1: 'b'}  ->  {True: 'b'}
{1.5: 'x'}[1.5]  ->  'x'
{(1, 2): 3}[(1, 2)]  ->  3
{None: 1}[None]  ->  1
{2.0: 'x'}[2]  ->  'x'
len({1, 1.0, True})  ->  1
{'b': 1, 'a': 2}  ->  {'b': 1, 'a': 2}
abs(-3)  ->  3
abs(-2.5)  ->  2.5
abs(-0.0)  ->  0.0
all([])  ->  True
any([])  ->  False
all([1, 0])  ->  False
any([0, 2])  ->  True
bool([])  ->  False
bool('0')  ->  True
bool(0.0)  ->  False
int('42')  ->  42
int(' -7 ')  ->  -7
int(3.9)  ->  3
int(-3.9)  ->  -3
int(True)  ->  1
float('1.5')  ->  1.5
float(' 2 ')  ->  2.0
float('1e3')  ->  1000.0
float('-inf')  ->  -inf
float('.5')  ->  0.5
float('5.')  ->  5.0
str(1.0)  ->  '1.0'
str(None)  ->  'None'
str(True)  ->  'True'
str([1, 'a', None])  ->  "[1, 'a', None]"
str((1,))  ->  '(1,)'
str(())  ->  '()'
str({})  ->  '{}'
str({1: 'a'})  ->  "{1: 'a'}"
repr('a')  ->  "'a'"
repr("it's")  ->  '"it\'s"'
repr('say "hi"')  ->  '\'say "hi"\''
repr('\'"')  ->  '\'\\\'"\''
repr('a\nb')  ->  "'a\\nb'"
repr('a\\b')  ->  "'a\\\\b'"
repr('\t')  ->  "'\\t'"
repr(1.5)  ->  '1.5'
repr({'a': [1]})  ->  "{'a': [1]}"
0.1 + 0.2  ->  0.30000000000000004
1e16  ->  1e+16
123456789.123  ->  123456789.123
1e-5  ->  1e-05
0.0001  ->  0.0001
1.5e300  ->  1.5e+300
1e22  ->  1e+22
-0.0  ->  -0.0
math.inf  ->  inf
-math.inf  ->  -inf
math.nan  ->  nan
100000000000000000.0  ->  1e+17
1.7976931348623157e308  ->  1.7976931348623157e+308
3.0  ->  3.0
2.5  ->  2.5
1/3  ->  0.3333333333333333
round(2.5)  ->  2
round(3.5)  ->  4
round(-2.5)  ->  -2
round(0.5)  ->  0
round(1.5)  ->  2
round(2.675, 2)  ->  2.67
round(1234.567, -2)  ->  1200.0
round(1250, -2)  ->  1200
round(1350, -2)  ->  1400
round(15, -1)  ->  20
round(25, -1)  ->  20
round(5, -1)  ->  0
round(-15, -1)  ->  -20
round(7, 2)  ->  7
round(1.005, 2)  ->  1.0
round(1e300, 2)  ->  1e+300
round(3.14159, 3)  ->  3.142
round(0.00001, 3)  ->  0.0
round(2.5, 0)  ->  2.0
divmod(7, 2)  ->  (3, 1)
divmod(-7, 2)  ->  (-4, 1)
divmod(7, -2)  ->  (-4, -1)
divmod(7.5, 2)  ->  (3.0, 1.5)
pow(2, 5)  ->  32
pow(2, -2)  ->  0.25
pow(2.0, 3)  ->  8.0
max(1, 3, 2)  ->  3
min([3, 1, 2])  ->  1
max('a', 'b')  ->  'b'
max([], default=7)  ->  7
min([], default=None)  ->  None
max([1, -5, 3], key=abs)  ->  -5
min([1, -5, 3], key=abs)  ->  1
max(1, -5, 3, key=abs)  ->  -5
max([(1, 'a'), (1, 'b')], key=lambda t: t[0])  ->  (1, 'a')
min([(1, 'a'), (1, 'b')], key=lambda t: t[0])  ->  (1, 'a')
max(1, 1.0)  ->  1
max(1.0, 1)  ->  1.0
sum([1, 2, 3])  ->  6
sum([1.5, 2])  ->  3.5
sum([], 5)  ->  5
sum([1], 5)  ->  6
sum([[1], [2]], [])  ->  [1, 2]
sum([True, True])  ->  2
sorted([3, 1, 2])  ->  [1, 2, 3]
sorted([3, 1, 2], reverse=True)  ->  [3, 2, 1]
sorted('bca')  ->  ['a', 'b', 'c']
sorted(['b', 'A', 'c'])  ->  ['A', 'b', 'c']
sorted([(1, 'b'), (1, 'a'), (0, 'z')])  ->  [(0, 'z'), (1, 'a'), (1, 'b')]
sorted([(1, 'b'), (1, 'a'), (0, 'z')], key=lambda t: t[0])  ->  [(0, 'z'), (1, 'b'), (1, 'a')]
sorted([(1, 'b'), (1, 'a'), (0, 'z')], key=lambda t: t[0], reverse=True)  ->  [(1, 'b'), (1, 'a'), (0, 'z')]
sorted({3: 1, 1: 2})  ->  [1, 3]
sorted([1.5, 1, True, 0])  ->  [0, 1, True, 1.5]
list(reversed([1, 2, 3]))  ->  [3, 2, 1]
list(reversed('abc'))  ->  ['c', 'b', 'a']
list(reversed(range(4)))  ->  [3, 2, 1, 0]
list(enumerate('ab'))  ->  [(0, 'a'), (1, 'b')]
list(enumerate('ab', 1))  ->  [(1, 'a'), (2, 'b')]
list(enumerate('ab', start=5))  ->  [(5, 'a'), (6, 'b')]
list(zip([1, 2, 3], 'ab'))  ->  [(1, 'a'), (2, 'b')]
list(zip())  ->  []
list(zip([1]))  ->  [(1,)]
tuple('ab')  ->  ('a', 'b')
list('ab')  ->  ['a', 'b']
set([1, 1])  ->  {1}
dict([('a', 1), ['b', 2]])  ->  {'a': 1, 'b': 2}
dict(a=1, b=2)  ->  {'a': 1, 'b': 2}
dict({'a': 1}, b=2)  ->  {'a': 1, 'b': 2}
len('')  ->  0
len({'a': 1})  ->  1
math.sqrt(2)  ->  1.4142135623730951
math.floor(-1.5)  ->  -2
math.ceil(-1.5)  ->  -1
math.ceil(1.2)  ->  2
math.trunc(-1.5)  ->  -1
math.floor(2)  ->  2
math.log(8, 2)  ->  3.0
math.log(math.e)  ->  1.0
math.log2(8)  ->  3.0
math.log2(1)  ->  0.0
math.log2(0.125)  ->  -3.0
math.log2(2 ** 0.5)  ->  0.5000000000000001
math.log10(1000)  ->  3.0
math.exp(0)  ->  1.0
math.hypot(3, 4)  ->  5.0
math.gcd(12, 18)  ->  6
math.gcd(0, 5)  ->  5
math.gcd(-4, 6)  ->  2
math.degrees(math.pi)  ->  180.0
math.radians(180)  ->  3.141592653589793
math.fabs(-2)  ->  2.0
math.isnan(math.nan)  ->  True
math.isinf(-math.inf)  ->  True
math.isclose(1, 1.0000000001)  ->  True
math.isclose(1, 1.1)  ->  False
math.isclose(math.inf, math.inf)  ->  True
math.isclose(math.inf, 1)  ->  False
math.isclose(0, 1e-12)  ->  False
math.atan2(1, 1)  ->  0.7853981633974483
math.atan2(1, -1)  ->  2.356194490192345
math.atan2(-1, -1)  ->  -2.356194490192345
math.atan2(-1, 1)  ->  -0.7853981633974483
math.atan2(1, 0)  ->  1.5707963267948966
math.atan2(-1, 0)  ->  -1.5707963267948966
math.atan2(0, -1)  ->  3.141592653589793
math.atan2(0, 1)  ->  0.0
math.atan2(0, 0)  ->  0.0
math.atan(1)  ->  0.7853981633974483
math.asin(1)  ->  1.5707963267948966
math.asin(-1)  ->  -1.5707963267948966
math.acos(1)  ->  0.0
math.acos(-1)  ->  3.141592653589793
math.sin(0)  ->  0.0
math.cos(0)  ->  1.0
math.pi  ->  3.141592653589793
math.tau  ->  6.283185307179586
math.e  ->  2.718281828459045
math.nan == math.nan  ->  False
f'{1.5}'  ->  '1.5'
f'{3:5}|'  ->  '    3|'
f'{3:<5}|'  ->  '3    |'
f'{3:^5}|'  ->  '  3  |'
f'{3:05}'  ->  '00003'
f'{-3:05}'  ->  '-0003'
f'{3:+}'  ->  '+3'
f'{3: }'  ->  ' 3'
f'{1234567:,}'  ->  '1,234,567'
f'{1234567:_}'  ->  '1_234_567'
f'{1234.5:,.2f}'  ->  '1,234.50'
f'{0.1234:.1%}'  ->  '12.3%'
f'{255:x}'  ->  'ff'
f'{255:X}'  ->  'FF'
f'{255:#x}'  ->  '0xff'
f'{255:08b}'  ->  '11111111'
f'{5:b}'  ->  '101'
f'{8:o}'  ->  '10'
f'{8:#o}'  ->  '0o10'
f'{65:c}'  ->  'A'
f'{1e10:g}'  ->  '1e+10'
f'{1e10:e}'  ->  '1.000000e+10'
f'{1e10:E}'  ->  '1.000000E+10'
f'{0.00001:g}'  ->  '1e-05'
f'{0.00001:G}'  ->  '1E-05'
f'{1.0:g}'  ->  '1'
f'{math.inf:f}'  ->  'inf'
f'{math.inf:F}'  ->  'INF'
f'{-math.inf:8.2f}|'  ->  '    -inf|'
f'{math.nan:5}|'  ->  '  nan|'
f'{-0.0:.1f}'  ->  '-0.0'
f'{0.0:+.1f}'  ->  '+0.0'
f'{-0.0:+.1f}'  ->  '-0.0'
f'{2.5:.0f}'  ->  '2'
f'{3.5:.0f}'  ->  '4'
f'{1.005:.2f}'  ->  '1.00'
f'{"ab":5}|'  ->  'ab   |'
f'{"ab":>5}|'  ->  '   ab|'
f'{"ab":*^6}|'  ->  '**ab**|'
f'{"abc":.2}|'  ->  'ab|'
f'{"abc":s}|'  ->  'abc|'
f'{"a"!r:>5}|'  ->  "  'a'|"
f'{[1]!s}'  ->  '[1]'
f'{{x}}'  ->  '{x}'
f'{1 if True else 2}'  ->  '1'
f'{ {"a": 1}["a"] }'  ->  '1'
f'{(lambda x: x * 2)(4)}'  ->  '8'
f'{3:{4 + 1}}|'  ->  '    3|'
f'{3.14159:{6}.{2}f}|'  ->  '  3.14|'
f'{1 != 2}'  ->  'True'
f'{"x" * (1 + 1)}'  ->  'xx'
f'{[1, 2][0]:>3}|'  ->  '  1|'
f'{"a:b"}'  ->  'a:b'
format(255, 'x')  ->  'ff'
format(3)  ->  '3'
format(1.5, '.3f')  ->  '1.500'
format(True)  ->  'True'
format(True, 'd')  ->  '1'
format(1234.5678, '.3')  ->  '1.23e+03'
format(0.5, '%')  ->  '50.000000%'
'{} {}'.format(1, 'a')  ->  '1 a'
'{0} {1} {0}'.format(1, 2)  ->  '1 2 1'
'{a}'.format(a=1)  ->  '1'
'{:>4}|'.format(2)  ->  '   2|'
'{{}}'.format()  ->  '{}'
[x * y for x in range(3) for y in range(3) if x != y]  ->  [0, 0, 0, 2, 0, 2]
[x for x in [1, 2, 3] if x > 1 if x < 3]  ->  [2]
{x: x * x for x in range(3)}  ->  {0: 0, 1: 1, 2: 4}
{x % 2 for x in range(5)}  ->  {0, 1}
[[y for y in range(x)] for x in range(3)]  ->  [[], [0], [0, 1]]
[a + b for a, b in [(1, 2), (3, 4)]]  ->  [3, 7]
1 if 0 else 2  ->  2
(1, 2) if 1 else 3  ->  (1, 2)
(lambda: 5)()  ->  5
0x1F  ->  31
0b101  ->  5
0o17  ->  15
1_000  ->  1000
.5  ->  0.5
1.  ->  1.0
1e3  ->  1000.0
1_0.5  ->  10.5
'a' 'b'  ->  'ab'
45000.5 * 45000  ->  2025022500.0
94906267.0 * 94906267.0  ->  9007199515875288.0
123456.789e3  ->  123456789.0
(3 > 2) > 1  ->  False
3 > 2 > 1  ->  True
1 == (2 > 1)  ->  True
(1, 2) == (1, 2) == (1, 2)  ->  True
1 < (2)  ->  True
(not 1) == 0  ->  True
len(range(9, 0, -3))  ->  3
list(range(9, 0, -3))  ->  [9, 6, 3]
0 in range(9, 0, -3)  ->  False
3 in range(9, 0, -3)  ->  True
{2147483647.0: 1}[2147483647]  ->  1
{-2147483648.0: 1}[-2147483648]  ->  1
{2147483647.0: 1}  ->  {2147483647.0: 1}
{0.5: 1, -0.5: 2}  ->  {0.5: 1, -0.5: 2}
{-0.0: 1}[0]  ->  1
{2147483648.0: 1}[2147483648.0]  ->  1
sorted([2147483647, -2147483647, 0])  ->  [-2147483647, 0, 2147483647]
sorted([0.0, -0.0, 0])  ->  [0.0, -0.0, 0]
sorted([-0.0, 0.0])  ->  [-0.0, 0.0]
sorted([math.inf, 1.5, -math.inf])  ->  [-inf, 1.5, inf]
sorted(['b', 'a'], key=lambda s: 0)  ->  ['b', 'a']
sorted([3, 1, 2], key=lambda n: 1.5)  ->  [3, 1, 2]
sorted([3, 1, 2], key=lambda n: -n)  ->  [3, 2, 1]
sorted([3, 1, 2], key=lambda n: -n, reverse=True)  ->  [1, 2, 3]
sorted([3, 1, 2], key=lambda n: 0.5 * n)  ->  [1, 2, 3]
sorted([3, 1, 2], key=lambda n: 0, reverse=True)  ->  [3, 1, 2]
sorted([(1, 2), (1, 2.0), (1, 1)])  ->  [(1, 1), (1, 2), (1, 2.0)]
sorted([True, 0, 1, False])  ->  [0, False, True, 1]
sorted(['a', 'B', '_', '1', ' '])  ->  [' ', '1', 'B', '_', 'a']
sorted(['ab', 'a', '', 'b'], reverse=True)  ->  ['b', 'ab', 'a', '']
sorted([[1, 'b'], [1, 'a']], reverse=True)  ->  [[1, 'b'], [1, 'a']]
round(123456, -3)  ->  123000
round(-0.4)  ->  0
round(0.05, 1)  ->  0.1
round(0.15, 1)  ->  0.1
round(0.25, 1)  ->  0.2
round(1e22, 1)  ->  1e+22
round(1e-10, 5)  ->  0.0
round(-1.5e-5, 5)  ->  -2e-05
round(12345.6789, -5)  ->  0.0
round(98765.4321, -5)  ->  100000.0
round(5.0, -1)  ->  0.0
round(15.0, -1)  ->  20.0
round(4.35, 1)  ->  4.3
round(1e15 + 0.3, 1) == 1e15 + 0.3  ->  True
'abc'[5:]  ->  ''
'abc'[2:1]  ->  ''
'abc'[::-2]  ->  'ca'
'abc'[-5:2]  ->  'ab'
'abc'[1:None]  ->  'bc'
[1, 2, 3][None:2]  ->  [1, 2]
[1, 2, 3][:0]  ->  []
[1, 2, 3][::3]  ->  [1]
[1, 2, 3][-1:-3:-1]  ->  [3, 2]
'a' * 3 + 'b'  ->  'aaab'
'x' in ['x'] and 'y' not in ('x',)  ->  True
min('b', 'a', 'c')  ->  'a'
min((2, 'a'), (1, 'z'))  ->  (1, 'z')
max(True, 0)  ->  True
min(2, 1.5, True)  ->  True
sum([0.1] * 3)  ->  0.30000000000000004
sum([1, 2.5, True], 1.5)  ->  6.0
[1, 2, 3] == [1, 2, 3.0]  ->  True
{'a': [1, {'b': 2}]} == {'a': [1, {'b': 2.0}]}  ->  True
(1, [2]) < (1, [3])  ->  True
[] < [0]  ->  True
() == ()  ->  True
{} == set()  ->  False
'1' == 1  ->  False
None != False  ->  True
not None  ->  True
~True  ->  -2
-True  ->  -1
+5  ->  5
-(-5)  ->  5
--5  ->  5
not not 1  ->  True
2 ** 3 ** 0  ->  2
-2 ** -2  ->  -0.25
4 // 2 ** 2  ->  1
7 - 2 * 3  ->  1
7 % 4 * 2  ->  6
1 | 2 ^ 3 & 1  ->  3
1 << 2 + 1  ->  8
8 >> 1 << 2  ->  16
1 + 2 == 3 and 4 > 3  ->  True
1 or 1 // 0  ->  1
0 and 1 // 0  ->  0
1 if 1 else 1 // 0  ->  1
1 in [1] == True  ->  False
'a' if '' else 'b' if 0 else 'c'  ->  'c'
[1, 2, 3][1] + (4, 5)[0]  ->  6
'abc'.upper().lower()[1]  ->  'b'
{'a': {'b': [1, 2]}}['a']['b'][-1]  ->  2
[[1, 2], [3, 4]][1][0]  ->  3
'%s'.replace('%', 'p')  ->  'ps'
'a.b.c'.split('.')[-1]  ->  'c'
'Hello World'.count('o')  ->  2
'  x'.strip().upper()  ->  'X'
' a,b '.strip().split(',')  ->  ['a', 'b']
'aaa'.find('a', 5)  ->  -1
'abc'.find('c', 0, 3)  ->  2
'abcabc'.find('c', 3)  ->  5
'a--b'.split('--')  ->  ['a', 'b']
'a b c'.split(' ', 0)  ->  ['a b c']
'a1b22'.replace('1', '').replace('2', '')  ->  'ab'
'abab'.replace('ab', 'a', 1)  ->  'aab'
'tEST'.lower() == 'test'  ->  True
''.join(sorted('hello'))  ->  'ehllo'
' '.join(['a', '', 'b'])  ->  'a  b'
f'{1:>3}{2:<3}{3:^3}|'  ->  '  12   3 |'
f'{-5:=+6d}|'  ->  '-    5|'
f'{5:=6}|'  ->  '     5|'
f'{12345.678:12,.1f}|'  ->  '    12,345.7|'
f'{0.5:.0%}'  ->  '50%'
f'{1e-7}'  ->  '1e-07'
f'{100000000000.0}'  ->  '100000000000.0'
f'{255:#X}'  ->  '0XFF'
f'{255:#b}'  ->  '0b11111111'
f'{-255:x}'  ->  '-ff'
f'{-5:b}'  ->  '-101'
f'{0:+}'  ->  '+0'
f'{1.5:+08.2f}'  ->  '+0001.50'
f'{-1.5:08.2f}'  ->  '-0001.50'
f'{1234567.891:,}'  ->  '1,234,567.891'
f'{1e100:.3e}'  ->  '1.000e+100'
f'{123456789:e}'  ->  '1.234568e+08'
f'{0:g}'  ->  '0'
f'{0.0001234:.2g}'  ->  '0.00012'
f'{100000:g}'  ->  '100000'
f'{1000000:g}'  ->  '1e+06'
f'{1.50:g}'  ->  '1.5'
f'{True}'  ->  'True'
f'{None!r:>6}'  ->  '  None'
f'{[1, "a"]}'  ->  "[1, 'a']"
f'{ {1: 2} }'  ->  '{1: 2}'
f'{1,2}'  ->  '(1, 2)'
f'{"q"!r}{{}}{1}'  ->  "'q'{}1"
f'{3.0}'  ->  '3.0'
f'{2 ** 0.5:.10f}'  ->  '1.4142135624'
f'a{1}b{2}c'  ->  'a1b2c'
'{:.2f} {:d} {:>4s}'.format(1.005, 3, 'a')  ->  '1.00 3    a'
'{a}{b}'.format(a=1, b='x')  ->  '1x'
'{!r}'.format('a')  ->  "'a'"
int('0')  ->  0
int('-0')  ->  0
int('+5')  ->  5
int('007')  ->  7
float('nan') == float('nan')  ->  False
float(True)  ->  1.0
int(2147483647.0)  ->  2147483647
bool(math.nan)  ->  True
str(-0.0)  ->  '-0.0'
str(1e100)  ->  '1e+100'
str(0.1)  ->  '0.1'
str(1.0e-10)  ->  '1e-10'
str(123456.0)  ->  '123456.0'
str((1, (2, [3, {4: (5,)}])))  ->  '(1, (2, [3, {4: (5,)}]))'
str({'a': None, 2: 'x'})  ->  "{'a': None, 2: 'x'}"
str({'a'})  ->  "{'a'}"
repr('')  ->  "''"
repr('é') == "'é'"  ->  True
list({'x': 1}.keys())  ->  ['x']
tuple([1, 2]) + (3,)  ->  (1, 2, 3)
tuple({'a': 1})  ->  ('a',)
dict([(1, 2), (1, 3)])  ->  {1: 3}
dict({1: 2}) == {1: 2}  ->  True
set('aab') == {'a', 'b'}  ->  True
list(zip('ab', [1, 2], (True, False)))  ->  [('a', 1, True), ('b', 2, False)]
list(enumerate([]))  ->  []
all([[], 1])  ->  False
any(['', 0, None, 'x'])  ->  True
math.floor(1e9)  ->  1000000000
math.ceil(-0.5)  ->  0
math.floor(-0.0)  ->  0
math.sqrt(0)  ->  0.0
math.log(1)  ->  0.0
math.exp(1) == math.e  ->  True
math.cos(math.pi)  ->  -1.0
math.degrees(1)  ->  57.29577951308232
math.hypot(1, 1)  ->  1.4142135623730951
math.isnan(1)  ->  False
math.gcd(0, 0)  ->  0
]===]) >= 615)
end)

test("results: expressions, where the mod differs from Python", function()
  assert(expressions([===[
True & False  ->  0
True | False  ->  1
True ^ True  ->  0
type(True & True)  ->  'int'
type(1 & True)  ->  'int'
range(0) == range(5, 5)  ->  False
range(0, 3, 2) == range(0, 4, 2)  ->  False
{'a': 1, 'b': 2}.keys()  ->  ['a', 'b']
len('héllo')  ->  6
1e15  ->  1e+15
5e-324  ->  4.94065645841247e-324
round(5e-324, 400)  ->  4.94065645841247e-324
format('ab', '04')  ->  'ab  '
f'{"x":>03}'  ->  '  x'
float('-0x10')  ->  -16.0
type(1) == int  ->  False
type(1.0)  ->  'float'
type('a')  ->  'str'
type(None)  ->  'NoneType'
type([])  ->  'list'
type({})  ->  'dict'
type(set())  ->  'set'
type((1,))  ->  'tuple'
type(True)  ->  'bool'
type(range(1))  ->  'range'
"\x41\u00e9"  ->  'A\\u00e9'
'\101'  ->  '\\101'
]===]) >= 27)
end)

-- { name, program, what it prints (with the tick), what is on the wires from some ticks on }
local PROGRAMS = {
  -- The same as in Python
  { "pop, insert, del and slices of lists", [==[
a = [1, 2, 3, 4, 5]
print(a.pop(-2), a.pop(0), a.pop(), a)
a.insert(-1, 9); a.insert(100, 8); a.insert(-100, 7); print(a)
b = [0, 1, 2, 3, 4, 5]
b[1:1] = [7, 8]; print(b)
b[1:3] = []; print(b)
b[2:4] = 'xyz'; print(b)
b[-1:] = [1, 2]; print(b)
b[:0] = b; print(len(b), b[0])
c = [9, 1, 9, 3, 9, 5, 9, 7]
del c[0]; del c[-1]; print(c)
c[1:3] = []; print(c)
c += (1, 2); c *= 2; print(c)
c.remove(1); c.reverse(); c.extend('ab'); print(c, c.index(1))
c.sort(key=str); print(c)
d = c.copy(); d.clear(); print(c == d, d)
c[0], c[1] = c[1], c[0]; print(c[0], c[1])
]==], [==[
[0] 4 1 5 [2, 3]
[0] [7, 2, 9, 3, 8]
[0] [0, 7, 8, 1, 2, 3, 4, 5]
[0] [0, 1, 2, 3, 4, 5]
[0] [0, 1, 'x', 'y', 'z', 4, 5]
[0] [0, 1, 'x', 'y', 'z', 4, 1, 2]
[0] 16 0
[0] [1, 9, 3, 9, 5, 9]
[0] [1, 9, 5, 9]
[0] [1, 9, 5, 9, 1, 2, 1, 9, 5, 9, 1, 2]
[0] [2, 1, 9, 5, 9, 1, 2, 1, 9, 5, 9, 'a', 'b'] 1
[0] [1, 1, 1, 2, 2, 5, 5, 9, 9, 9, 9, 'a', 'b']
[0] False []
[0] 1 1
]==] },
  { "dicts", [==[
d = {'a': 1, 'b': 2, 'c': 3}
print(d.pop('a'), d.pop('zz', 5), d.pop('zz', None), d)
print(d.setdefault('b', 9), d.setdefault('x', 9), d.setdefault('n'), d)
e = d | {'b': 0} | {'q': 1}
print(e, d['b'])
d |= {'b': 7}; d.update({'b': 8}, k=1); print(d)
del d['b']; d['b'] = 1; print(list(d), 'b' in d, len(d))
for k, v in d.items():
    print(k, v)
for k in d:
    d[k] = 0
print(d == {'c': 0, 'x': 0, 'n': 0, 'k': 0, 'b': 0}, list(d.values()))
f = d.copy(); f.clear(); print(f, len(d))
g = {(1, 'a'): 1, None: 2, 2.5: 3, False: 4, 'x': 5}
print(g[1, 'a'], g[None], g[2.5], g[0], 0.0 in g)
g[0] += 10; g['x'] **= 2; print(g)
del g[1, 'a']; print(len(g), {1: 2} == {1.0: 2.0}, {} == {})
print(1 | 2 & 3 ^ 1, {1: 1} | {2: 2} == {1: 1, 2: 2})
]==], [==[
[0] 1 5 None {'b': 2, 'c': 3}
[0] 2 9 None {'b': 2, 'c': 3, 'x': 9, 'n': None}
[0] {'b': 0, 'c': 3, 'x': 9, 'n': None, 'q': 1} 2
[0] {'b': 8, 'c': 3, 'x': 9, 'n': None, 'k': 1}
[0] ['c', 'x', 'n', 'k', 'b'] True 5
[0] c 3
[0] x 9
[0] n None
[0] k 1
[0] b 1
[0] True [0, 0, 0, 0, 0]
[0] {} 5
[0] 1 2 3 4 True
[0] {(1, 'a'): 1, None: 2, 2.5: 3, False: 14, 'x': 25}
[0] 4 True True
[0] 3 True
]==] },
  { "sets", [==[
s = {3, 1}
s.add(2); s.add(2); s.discard(9); s.discard(3); print(len(s), 1 in s, 3 in s)
t = s.copy(); t.clear(); t.add('x'); print(len(s), t)
u = s | {5}; u |= {6}; u &= {1, 5, 6}; u -= {6}; u ^= {1, 7}; print(sorted(u))
print(sorted({1, 2}.union([2, 3])), {1, 2}.intersection([2, 3]), {1, 2}.difference([2]))
print({1, 2} <= {1, 2, 3}, {1, 5} >= {5}, {1} == {1.0}, {1, 2} != {1})
while s:
    s.remove(sorted(s)[0])
print(s, set(), len(set('hello')))
]==], [==[
[0] 2 True False
[0] 2 {'x'}
[0] [5, 7]
[0] [1, 2, 3] {2} {1}
[0] True True True True
[0] set() set() 4
]==] },
  { "loops, break, continue, else and nesting", [==[
for i in range(3):
    for j in range(3):
        if j == 1: continue
        if i == 1: break
        print(i, j)
n = 0
while n < 5:
    n += 1
    if n == 4: break
while n: n -= 1
print('done', n)
for a, (b, c) in [(1, (2, 3)), (4, [5, 6])]: print(a, b, c)
for x in 'ab': print(x, end=',')
print()
for i in range(3): pass
print(i)
l = [1, 2, 3]
for x in l:
    if x < 3: l.append(x + 10)
print(l)
for i in range(10, 0, -4): print(i, end=' ')
print('.')
]==], [==[
[0] 0 0
[0] 0 2
[0] 2 0
[0] 2 2
[0] done 0
[0] 1 2 3
[0] 4 5 6
[0] a,b,
[0] 2
[0] [1, 2, 3, 11, 12]
[0] 10 6 2 .
]==] },
  { "return in the middle of a loop leaves nothing behind", [==[
def find(x, l):
    for i, v in enumerate(l):
        for w in v:
            if w == x: return i
    return -1
print(1 + find(3, [[1], [2, 3]]) * 10, [find(9, [[1]]), find(1, [[1]])], {'k': find(2, [[1], [2]])})
def nothing():
    for i in range(3):
        while True:
            return
print(nothing(), [nothing(), 1])
]==], [==[
[0] 11 [-1, 0] {'k': 1}
[0] None [None, 1]
]==] },
  { "functions: defaults, names, recursion, globals and closures", [==[
def f(a, b=2, c='x'): return (a, b, c)
print(f(1), f(1, 3), f(1, c=4), f(c=1, a=2), f(b=0, a=0))
def fib(n): return n if n < 2 else fib(n - 1) + fib(n - 2)
print(fib(12))
total = 0
def add(n):
    global total
    total += n
    return total
print(add(1) + add(2), total)
def outer(n): return lambda x: x + n
g = outer(10); h = outer(20); print(g(1), h(1), outer(5)(5))
fs = [lambda x: x * 2, abs, f]
print(fs[0](4), fs[1](-4), fs[2](1), [k(3) for k in fs[:2]])
def order(x):
    print('eval', x)
    return x
print(f(order(1), b=order(2), c=order(3)))
order(1) + order(2) * order(3)
print(order(0) and order(1) or order(2))
print(order(1) < order(3) < order(2))
def shadow(total):
    total += 1
    return total
print(shadow(5), total)
def empty(): pass
print(empty())
]==], [==[
[0] (1, 2, 'x') (1, 3, 'x') (1, 2, 4) (2, 2, 1) (0, 0, 'x')
[0] 144
[0] 4 3
[0] 11 21 10
[0] 8 4 (1, 2, 'x') [6, 3]
[0] eval 1
[0] eval 2
[0] eval 3
[0] (1, 2, 3)
[0] eval 1
[0] eval 2
[0] eval 3
[0] eval 0
[0] eval 2
[0] 2
[0] eval 1
[0] eval 3
[0] eval 2
[0] False
[0] 6 3
[0] None
]==] },
  { "assignments", [==[
a = b = [1]
a.append(2); print(b, a is b)
x, y = 1, 2
x, y = y, x; print(x, y)
(p, q), r = (1, 2), 3; print(p, q, r)
[m, n] = 'ab'; print(m, n)
i = 0
l = [0, 0, 0]
i, l[i] = 1, 5; print(i, l)
v = 7
v += 1; v -= 2; v *= 3; v //= 4; v **= 2; v %= 10; v <<= 3; v |= 1; v &= 0xF; v ^= 2; v >>= 1; print(v)
v /= 2; print(v)
s = 'a'; s += 'b'; s *= 2; print(s)
z = 5; del z
z = 6; print(z)
t = 1,; print(t)
t = 1, 2; print(t, (1), ())
c = 1; d = c if c > 5 else -c; print(d)
n = [[1, 2], [3]]; n[0][1] += 5; n[1] += [4]; print(n)
]==], [==[
[0] [1, 2] True
[0] 2 1
[0] 1 2 3
[0] a b
[0] 1 [0, 5, 0]
[0] 1
[0] 0.5
[0] abab
[0] 6
[0] (1,)
[0] (1, 2) 1 ()
[0] -1
[0] [[1, 7], [3, 4]]
]==] },
  { "print", [==[
print(1, 'a', None, [1, 'b'], sep='-')
print(1, 2, sep=None, end=None)
print('a', end='')
print('b', end='!')
print()
print('x', 'y', sep='', end='|\n')
print()
print('', 1)
print(True, 1.0, -0.0, (1,), {1: 2})
]==], [==[
[0] 1-a-None-[1, 'b']
[0] 1 2
[0] ab!
[0] xy|
[0]
[0]  1
[0] True 1.0 -0.0 (1,) {1: 2}
]==] },
  { "comprehensions", [==[
x = 5
print([x * 2 for x in range(3)])
print([[i * j for j in range(3)] for i in range(2)])
print({k: v for k, v in zip('abc', range(9))}, {c for c in 'aa'})
def f(n): return [n + i for i in range(2) if n]
print(f(3), f(0), [y for z in [[1, 2], [3]] for y in z])
print([(lambda q: q + i)(1) for i in range(3)])
print(sum([1 for c in 'banana' if c == 'a']))
]==], [==[
[0] [0, 2, 4]
[0] [[0, 0, 0], [0, 1, 2]]
[0] {'a': 0, 'b': 1, 'c': 2} {'a'}
[0] [3, 4] [] [1, 2, 3]
[0] [1, 2, 3]
[0] 3
]==] },
  { "numbers: ints, floats and rounding", [==[
print(7 // 2 * 2 + 7 % 2, -7 // 2 * 2 + -7 % 2, 7.0 // 2, 7 / 2, 6 / 2)
print(2147483647 - 1, -2147483647 - 1, 46340 * 46340)
print(int(2.0 ** 30), int(-0.9))
print(0.1 * 3, 1 / 3 * 3, 1e308 * 10, -1e308 * 10, 2 ** 0.5 * 2 ** 0.5)
print(1 == 1.0, 1 is not None, 0.0 == -0.0, 3 > 2.5, 2 < 2.0000001)
print(round(0.5) + round(1.5) + round(2.5), round(-1.5))
print(5 // 0.3, 5 % 0.3, -5 % 0.3, 5.5 // -1.5, 5.5 % -1.5)
print(1.0 * 3, 3 - 1.0, 2 ** 3.0, 4 ** 0.5, (-1) ** 2, 2 ** 3 ** 2, -3 ** 2)
print(10 - 5 - 2, 2 * 3 % 4, 1 + 2 << 1, 1 << 1 + 1, 6 & 3 == 3, not 1 == 2)
]==], [==[
[0] 7 -7 3.0 3.5 3.0
[0] 2147483646 -2147483648 2147395600
[0] 1073741824 0
[0] 0.30000000000000004 1.0 inf -inf 2.0000000000000004
[0] True True True True True
[0] 4 -2
[0] 16.0 0.20000000000000018 0.09999999999999981 -4.0 -0.5
[0] 3.0 2.0 8.0 2.0 1 512 -9
[0] 3 2 6 4 False True
]==] },
  { "sorting is stable, and comparing nested values", [==[
l = [('b', 1), ('a', 2), ('b', 0), ('a', 1)]
print(sorted(l, key=lambda t: t[0]))
print(sorted(l, key=lambda t: t[0], reverse=True))
l.sort(key=lambda t: (t[0], -t[1])); print(l)
print(sorted([[2], [1, 5], [1]]), sorted([3, 2.5, True]), max('b', 'ab', 'c'))
print(max({'a': 3, 'b': 9}.items(), key=lambda t: t[1]), min('hello'), max([[1, 2], [1, 3]]))
]==], [==[
[0] [('a', 2), ('a', 1), ('b', 1), ('b', 0)]
[0] [('b', 1), ('b', 0), ('a', 2), ('a', 1)]
[0] [('a', 2), ('a', 1), ('b', 1), ('b', 0)]
[0] [[1], [1, 5], [2]] [True, 2.5, 3] c
[0] ('b', 9) e [1, 3]
]==] },
  { "strings", [==[
s = 'Iron Plate'
print(s.lower().replace(' ', '-'), s[0], s[-1], s[::2], len(s), 'Plate' in s)
print('a-b-c'.split('-'), '-'.join(['1', '2']), 'x'.join('abc'), 'a\tb\n c'.split())
print('%', 'a%b', "it's", 'tab\tx', 'q"q')
print('abc' * 2 + 'd', 'abc' < 'abd', 'Z' < 'a', '10' < '9')
for i, c in enumerate('xy'): print(i, c)
print('a=1'.split('='), 'k: v: w'.split(': ', 1), 'none'.find('e'), 'x'.index('x'))
print('{:>5}|{:<5}|{:^5}|'.format('a', 'b', 'c'), '{1}{0}'.format(1, 2), '{:03d}'.format(7))
name = 'ab'; w = 6; print(f'{name!r} {name:>{w}} {w:03} {w / 4:.2f}')
]==], [==[
[0] iron-plate I e Io lt 10 True
[0] ['a', 'b', 'c'] 1-2 axbxc ['a', 'b', 'c']
[0] % a%b it's tab	x q"q
[0] abcabcd True True True
[0] 0 x
[0] 1 y
[0] ['a', '1'] ['k', 'v: w'] 3 0
[0]     a|b    |  c  | 21 007
[0] 'ab'     ab 006 1.50
]==] },
  { "values that count as true, and is", [==[
print([bool(v) for v in [0, 1, 0.0, '', 'a', [], [0], (), {}, {1: 1}, None, True, range(0), range(1)]])
a = None; b = [1]; c = b
print(a is None, b is c, b is not [1], a is not None, True is True, b == [1])
print(not a and b, a or 5, b and 0, a if a else 'n')
]==], [==[
[0] [False, True, False, False, True, False, True, False, False, True, False, True, False, True]
[0] True True True False True True
[0] [1] 5 0 n
]==] },
  -- The mod's own, and where it differs from Python
  { "not as in Python: comprehensions in the main program, and the order of named arguments", [==[
x = 5
print([x for x in range(3)], x)
def g():
    i = 9
    return [i for i in range(2)], i
print(g())
def order(x):
    print('eval', x)
    return x
def f(a, b=2, c=3): return (a, b, c)
print(f(order(1), c=order(3), b=order(2)))
]==], [==[
[0] [0, 1, 2] 2
[0] ([0, 1], 1)
[0] eval 1
[0] eval 2
[0] eval 3
[0] (1, 2, 3)
]==] },
  { "random: numbers after a seed never change", [==[
random.seed(7)
print([random.randint(1, 100) for i in range(6)], random.randint(-2147483648, 2147483647))
print(random.random(), random.uniform(1, 2), random.uniform(5, -5))
print(random.choice([1, 2, 3, 4]), random.choice('abcdef'), random.choice(range(50)), random.choice((7, 8)))
l = list(range(8)); random.shuffle(l); print(l)
random.seed(7); print(random.randint(1, 100))
random.seed(7.5); print(random.randint(1, 100))
random.seed(-1); print(random.randint(1, 100), random.randint(3, 3))
random.seed(); a = random.randint(1, 1000); random.seed(); print(a, random.randint(1, 1000))
]==], [==[
[0] [61, 51, 21, 87, 25, 55] 333478624
[0] 0.04386350465938449 1.710889239795506 -2.890391459222883
[0] 3 f 1 8
[0] [1, 5, 7, 3, 2, 6, 0, 4]
[0] 61
[0] 61
[0] 25 3
[0] 952 952
]==] },
  { "random: numbers without a seed come from the tick and the processor", [==[
print(random.randint(1, 1000000), random.random())
wait(3)
print(random.randint(1, 1000000))
random.seed(); print(random.randint(1, 1000000))
]==], [==[
[0] 129952 0.9747592338826507
[3] 997713
[3] 523821
]==] },
  { "values that are not as in Python", [==[
print(type(1), type(1.5), type('a'), type(None), type(True), type(range(1)), type(print), type(lambda: 1))
print(True & False, True | False, 1e15, 1e16, range(3) == range(3), len('é'))
print({1: 2}.keys(), {1: 2}.values(), {1: 2}.items())
print('\q', 'a\\q', '\x41')
print(2147483647 + 1, -2147483648 - 1, 65536 * 65536, 2147483647 * 2147483647, 100000 * 100000, 1 << 31, 3 << 31, 2 ** 31, 2 ** 40, 0xFFFFFFFF, 4294967295 - 1)
print(int(3e9), int(-3e9), int('4294967295'), -2147483648 // -1, abs(-2147483648), sum([2147483647, 1]))
print(123456789 * 987654321, -123456789 * 987654321, 2147483647 ** 2, 7 ** 20, 2147483647 * 3 + 5)
]==], [==[
[0] int float str NoneType bool range builtin_function function
[0] 0 1 1e+15 1e+16 True 2
[0] [1] [2] [(1, 2)]
[0] \q a\q A
[0] -2147483648 2147483647 0 1 1410065408 -2147483648 -2147483648 -2147483648 0 -1 -2
[0] -1294967296 1294967296 -1 -2147483648 -2147483648 -2147483648
[0] -67153019 67153019 1 -1199696159 -2147483646
]==] },
  { "wires: reading them whole, with math, and as dicts", [==[
print(input, len(input), input['iron-plate'], input.A, input.B, input.zz, input['signal-A'])
print(input.red, input.green, input.red.A, input.green['A'])
print('A' in input, 'C' in input, 'iron-plate' in input.green, list(input), [s for s, v in input.red.items()])
s = input
print(s['iron-plate'], s.get('A'), s.get('C'), s.get('C', 9), s == input, s)
print(input * 2, 3 * input.red, input // 2, input / 4, input % 3, input.red / -3)
print(input.red + input.green == input, input.red - input.green, max(input.values()))
d = dict(input); d['A'] = 0; print(d, input.A, sum(input.values()), sorted(input.keys()))
for sig, v in input: print(sig, v)
for w in (input.red, input.green): print(len(w))
print(bool(input), input == {}, input.quality('normal'), repr(input.red))
]==], [==[
[0] {'copper-plate': 1, 'iron-plate': 10, 'signal-A': -2, 'signal-B': 3} 4 10 -2 3 0 -2
[0] {'iron-plate': 10, 'signal-A': 5} {'copper-plate': 1, 'signal-A': -7, 'signal-B': 3} 5 -7
[0] True False False [('copper-plate', 1), ('iron-plate', 10), ('signal-A', -2), ('signal-B', 3)] ['iron-plate', 'signal-A']
[0] 10 -2 0 9 True {'copper-plate': 1, 'iron-plate': 10, 'signal-A': -2, 'signal-B': 3}
[0] {'copper-plate': 2, 'iron-plate': 20, 'signal-A': -4, 'signal-B': 6} {'iron-plate': 30, 'signal-A': 15} {'iron-plate': 5, 'signal-A': -1, 'signal-B': 1} {'iron-plate': 2} {'copper-plate': 1, 'iron-plate': 1, 'signal-A': 1} {'iron-plate': -3, 'signal-A': -1}
[0] True {'copper-plate': -1, 'iron-plate': 10, 'signal-A': 12, 'signal-B': -3} 10
[0] {'copper-plate': 1, 'iron-plate': 10, 'signal-A': -2, 'signal-B': 3, 'A': 0} -2 12 ['copper-plate', 'iron-plate', 'signal-A', 'signal-B']
[0] copper-plate 1
[0] iron-plate 10
[0] signal-A -2
[0] signal-B 3
[0] 2
[0] 3
[0] True False {'copper-plate': 1, 'iron-plate': 10, 'signal-A': -2, 'signal-B': 3} {'iron-plate': 10, 'signal-A': 5}
]==], { [0] = { red = { A = 5, ["iron-plate"] = 10 }, green = { A = -7, B = 3, ["copper-plate"] = 1 } } } },
  { "outputs: read back, computed names, whole wires and clear", [==[
output.A = 5; print(output.A, output['A'], output)
name = 'B'; output[name] = 3; output[name] += 4; output[name] *= 2; print(output[name], output.B)
output.red.C = 1; output.green.C = 2; print(output.red.C, output.green.C, output.red, output.green)
output['iron-plate'] = 1.9; output['copper-plate'] = -1.9; output.D = True; print(output)
output = {'A': 1, 'B': 0, 'iron-plate': 2}; print(output, len(output))
output.red = input * 2; print(output.red, output.green)
output = input + output; print(output)
clear(output.red); print(output.red, output.green)
output.set('X', 4); output.green.set('Y', 5); print(output.green, output.red)
output.A += 1; output.red.A -= 5; print(output.red.A, output.green.A)
clear(output); print(output, bool(output))
output.E = 2147483647; output.E += 1; print(output.E)
]==], [==[
[0] 5 5 {'signal-A': 5}
[0] 14 14
[0] 1 2 {'signal-A': 5, 'signal-B': 14, 'signal-C': 1} {'signal-A': 5, 'signal-B': 14, 'signal-C': 2}
[0] {'copper-plate': -1, 'iron-plate': 1, 'signal-A': 5, 'signal-B': 14, 'signal-C': 1, 'signal-D': 1}
[0] {'iron-plate': 2, 'signal-A': 1} 2
[0] {'iron-plate': 20, 'signal-A': 10, 'signal-B': 6} {'iron-plate': 2, 'signal-A': 1}
[0] {'iron-plate': 30, 'signal-A': 15, 'signal-B': 9}
[0] {} {'iron-plate': 30, 'signal-A': 15, 'signal-B': 9}
[0] {'iron-plate': 30, 'signal-A': 15, 'signal-B': 9, 'signal-X': 4, 'signal-Y': 5} {'signal-X': 4}
[0] -4 1
[0] {} False
[0] -2147483648
]==], { [0] = { red = { A = 5, ["iron-plate"] = 10 }, green = { B = 3 } } } },
  { "waits: what each returns, and when", [==[
print(wait_change())
print(wait_signal('A'))
print(wait_gt('A', 5), wait_lt('A', 100))
print(wait_eq('B', 4))
print(wait_neq('B', 4))
print(wait_any('X', 'B', 'A'), wait_any(['X', 'A']), wait_any('A', 'B', input.red), wait_any(input.green.B))
print(wait_empty())
print(wait_nonempty())
print(wait_power(), wait_until(lambda: input.A * 3))
print(wait_gt('A', 1e6, timeout=2), wait_change(timeout=0), wait_eq('A', 1, timeout=0), wait_until(lambda: 0, timeout=1))
]==], [==[
[2] [('signal-A', 2), ('signal-Z', 1)]
[4] ('signal-A', 3)
[6] ('signal-A', 6) ('signal-A', 6)
[8] ('signal-B', 4)
[9] ('signal-B', 5)
[9] ('signal-B', 5) ('signal-A', 6) ('signal-A', 6) ('signal-B', 5)
[12] True
[15] [('signal-A', 1), ('signal-B', 2)]
[15] True 3
[18] None None ('signal-A', 1) None
]==], { [0] = { red = { A = 1 } }, [2] = { red = { A = 2, Z = 1 } }, [4] = { red = { A = 3 } }, [6] = { red = { A = 6 } },
  [8] = { green = { B = 4 } }, [9] = { green = { B = 5 } }, [12] = { red = {}, green = {} }, [15] = { red = { B = 2, A = 1 } } } },
  { "waits: numbers of ticks and thresholds that aren't whole", [==[
wait(2.9); print('a')
wait(1.0); print('b')
wait(True); print('c')
print(wait_gt('A', 2.5, timeout=20))
print(wait_lt('A', 2.5, timeout=1.9))
print(wait_lt('A', 2.5, timeout=0.9))
print(wait_lt('A', 2.5, timeout=-3))
print(wait_eq('A', 3.0), wait_neq('A', 3.5), wait_gt('A', -math.inf), wait_lt('A', math.inf))
print(wait_eq('A', 3.5, timeout=2), wait_eq('A', math.nan, timeout=1), wait_neq('A', math.nan))
]==], [==[
[2] a
[3] b
[4] c
[6] ('signal-A', 3)
[7] None
[7] None
[7] None
[7] ('signal-A', 3) ('signal-A', 3) ('signal-A', 3) ('signal-A', 3)
[10] None None ('signal-A', 3)
]==], { [0] = { red = { A = 2 } }, [6] = { red = { A = 3 } } } },
  { "waits: one wire only", [==[
print(wait_signal(input.red.A))
print(wait_change(input.red))
print(wait_change(wire=input.green))
print(wait_gt(input.green.A, 5), wait_gt('A', 100, wire=input.red, timeout=1))
print(wait_empty(input.red))
print(wait_nonempty(input.red))
r = ref(input.green); print(wait_any(r.A, r.B), wait_nonempty(r), r.A, len(r))
]==], [==[
[2] ('signal-A', 2)
[4] [('signal-A', 3)]
[6] [('signal-A', 9)]
[7] ('signal-A', 9) None
[12] True
[14] [('signal-C', 1)]
[14] ('signal-A', 8) [('signal-A', 8)] 8 1
]==], { [0] = { red = { A = 1 } }, [1] = { green = { A = 1 } }, [2] = { red = { A = 2 } }, [3] = { green = { A = 2 } }, [4] = { red = { A = 3 } },
  [5] = { red = { A = 4 } }, [6] = { green = { A = 9 } }, [7] = { green = { A = 8 } }, [12] = { red = {} }, [14] = { red = { C = 1 } } } },
  { "waits: any and every signal", [==[
print(wait_gt(ANY_SIGNAL, 5))
print(wait_gt(EVERY_SIGNAL, 5))
print(wait_signal(ANY_SIGNAL))
print(wait_any(ANY_SIGNAL), wait_neq(ANY_SIGNAL, 6), wait_lt(ANY_SIGNAL, 9, input.green, timeout=1))
print(wait_eq(EVERY_SIGNAL, 0), wait_neq('signal-anything', 0, timeout=1))
]==], [==[
[2] ('iron-plate', 7)
[4] [('signal-A', 6), ('signal-B', 6)]
[6] ('signal-B', 7)
[7] ('signal-A', 6) ('signal-B', 7) None
[10] [] None
]==], { [0] = { red = { A = 1, B = 2 } }, [2] = { red = { A = 1, B = 6, ["iron-plate"] = 7 } }, [4] = { red = { A = 6, B = 6 } }, [6] = { red = { A = 6, B = 7 } }, [9] = { red = {} } } },
  { "waits: or equal, at the value and next to it", [==[
print(wait_gte('A', 5), wait_lte('A', 5))
print(wait_gte('A', 6, timeout=0), wait_lte('A', 4, timeout=0), wait_gte('A', 6, timeout=2))
print(wait_gte('A', 6), wait_lte('A', 6))
print(wait_lte('A', 5.5), wait_gte('A', 5.5, timeout=0), wait_gte('A', 4.5), wait_gte('A', math.nan, timeout=0))
print(wait_lte('X', 0), wait_gte('X', 0), wait_gte('X', 1, timeout=0))
print(wait_gte(input.green.B, 3), wait_gte('B', 3, input.red, timeout=0), wait_lte('B', 2, wire=input.red))
s = ref(input.green.B); w = ref(input.green)
print(wait_gte(s, 3), wait_lte(s, 2, timeout=0), wait_lte('B', 3, w), wait_gte('A', s, timeout=0), wait_lte(s, s))
print(wait_gte(s, 3, input.red))
]==], [==[
[2] ('signal-A', 5) ('signal-A', 5)
[4] None None None
[6] ('signal-A', 6) ('signal-A', 6)
[8] ('signal-A', 5) None ('signal-A', 5) None
[8] ('signal-X', 0) ('signal-X', 0) None
[8] ('signal-B', 3) None ('signal-B', 0)
[8] ('signal-B', 3) None ('signal-B', 3) ('signal-A', 5) ('signal-B', 3)
[8] error: line 9: wait_gte(): all signals must be on the same wire
]==], { [0] = { red = { A = 4 }, green = { B = 3 } }, [2] = { red = { A = 5 } }, [6] = { red = { A = 6 } }, [8] = { red = { A = 5 } } } },
  { "waits: or equal, any and every signal", [==[
print(wait_gte(ANY_SIGNAL, 5), wait_lte(ANY_SIGNAL, 1), wait_gte(ANY_SIGNAL, 6, timeout=0), wait_lte(ANY_SIGNAL, 0, timeout=0))
print(wait_gte(EVERY_SIGNAL, 1), wait_lte(EVERY_SIGNAL, 5), wait_gte(EVERY_SIGNAL, 2, timeout=0), wait_lte(EVERY_SIGNAL, 4, timeout=0))
print(wait_gte(EVERY_SIGNAL, 5))
print(wait_gte(EVERY_SIGNAL, 9, input.green), wait_lte(EVERY_SIGNAL, -9, input.green))
print(wait_signal(EVERY_SIGNAL))
]==], [==[
[1] ('signal-B', 5) ('signal-A', 1) None None
[1] [('signal-A', 1), ('signal-B', 5)] [('signal-A', 1), ('signal-B', 5)] None None
[3] [('signal-A', 5), ('signal-B', 5)]
[3] [] []
[3] error: line 5: EVERY_SIGNAL works with wait_lt, wait_gt, wait_lte, wait_gte, wait_eq and wait_neq
]==], { [0] = { red = { A = 1, B = 4 } }, [1] = { red = { A = 1, B = 5 } }, [3] = { red = { A = 5, B = 5 } } } },
  { "handlers: or equal, once each time it becomes true", [==[
def say(k): return lambda sig, v: print(k, sig, v)
on_gte('A', 5, say('gte'))
h = on_lte('A', 3, say('lte'))
on_gte(ref(input.green.B), 2, say('green'))
on_lte('B', 1, input.green, say('green low'))
on_gte(ANY_SIGNAL, 9, say('any'))
on_gte(EVERY_SIGNAL, 5, input.red, lambda s: print('every', s))
wait(12); print(unhook(h)); wait(3); unhook()
]==], [==[
[1] green low signal-B 0
[2] gte signal-A 5
[2] every [('signal-A', 5)]
[5] lte signal-A 3
[7] gte signal-A 9
[7] any signal-A 9
[7] every [('signal-A', 9)]
[9] green signal-B 2
[12] True
]==], { [0] = { red = { A = 4 } }, [2] = { red = { A = 5 } }, [3] = { red = { A = 6 } }, [4] = { red = { A = 4 } }, [5] = { red = { A = 3 } },
  [6] = { red = { A = 2 } }, [7] = { red = { A = 9 } }, [9] = { green = { B = 2 } }, [10] = { green = { B = 3 } }, [13] = { red = { A = 1 } } } },
  { "handlers: what they are called with, and when", [==[
def low(sig, v, tag='low'): print(tag, sig, v)
def high(sig, v): print('high', sig, v)
def changed(c): print('changed', c)
def make(k): return lambda sig, v: print(k, sig, v)
on_lt('A', 3, low)
h = on_gt('A', 5, high)
on_eq('A', 7, make('seven'))
on_neq('B', 0, make('B is'))
on_any('X', 'Y', make('any'))
on_signal('B', make('B now'))
on_empty(lambda: print('empty'))
on_nonempty(print)
on_change(input.red, changed)
wait(10)
print('main'); unhook(h); wait(4); unhook(); print('end', tick())
]==], [==[
[1] [('signal-A', 4)]
[2] high signal-A 7
[2] seven signal-A 7
[2] changed [('signal-A', 7)]
[3] changed [('signal-A', 8)]
[4] 1 signal-A 2
[4] B is signal-B 5
[4] B now signal-B 5
[4] changed [('signal-A', 2)]
[6] B now signal-B 0
[6] empty
[6] changed [('signal-A', 0)]
[8] any signal-X 1
[8] [('signal-X', 1), ('signal-Y', 2)]
[8] changed [('signal-X', 1)]
[10] main
[11] changed [('signal-A', 9), ('signal-X', 0)]
[14] end 14
]==], { [0] = { red = { A = 4 } }, [2] = { red = { A = 7 } }, [3] = { red = { A = 8 } }, [4] = { red = { A = 2 }, green = { B = 5 } }, [6] = { red = {}, green = {} },
  [8] = { red = { X = 1 }, green = { Y = 2 } }, [11] = { red = { A = 9 }, green = {} }, [15] = { red = { A = 1 } } } },
  { "handlers: one with a default for its extra parameter gets the handle", [==[
def once(sig, v, h):
    print(sig, v, type(h)); unhook(h)
def changes(c, h=None): print(len(c), h is None)
on_gt('A', 1, once)
on_change(changes)
def slow(sig, v):
    print('slow', v, tick()); output.R += v
on_neq('B', 0, slow)
on_gt('B', 1, slow)
wait(12); print(output)
]==], [==[
[1] signal-A 2 int
[1] 1 False
[2] 1 False
[3] 1 False
[4] 2 False
[4] slow 1 4
[5] 1 False
[5] slow 2 5
[12] {'signal-R': 3}
[12] end of program, waiting for events
]==], { [0] = {}, [1] = { red = { A = 2 } }, [2] = { red = {} }, [3] = { red = { A = 3 } }, [4] = { red = { B = 1 } }, [5] = { red = { B = 2 } } } },
  { "references", [==[
r = ref(input.red.A); w = ref(input); o = ref(output); g = ref(output.green)
print(r, w, o, r + 1, w.A, w['iron-plate'], type(r), type(w), w == input, r == 5)
o.A = 3; o['B'] = 4; o.A += 1; g.C = 7; print(output, output.red, output.green)
def put(to, v): to.set(v)
put(ref(output.red.Z), 8); print(output.red.Z, output.green.Z)
print([r, w], {'k': r}['k'] * 2, str(r), f'{r}', len(w), 'A' in w, dict(w))
wait(3); print(r + 0, w.A, max(r, 1), r > 5, r is r, bool(r))
clear(g); print(output.green, output.red.A)
]==], [==[
[0] 5 {'iron-plate': 2, 'signal-A': 5} {} 6 5 2 signal_ref wire_ref True True
[0] {'signal-A': 4, 'signal-B': 4} {'signal-A': 4, 'signal-B': 4} {'signal-A': 4, 'signal-B': 4, 'signal-C': 7}
[0] 8 0
[0] [ref(input.red.A), ref(input)] 10 5 5 2 True {'iron-plate': 2, 'signal-A': 5}
[3] 9 9 9 True True True
[3] {} 4
]==], { [0] = { red = { A = 5, ["iron-plate"] = 2 } }, [2] = { red = { A = 9 } } } },
  { "one part of a statement per line", [==[
def f(a,
      b=[1,
         2],
      c=None):
    return (a,
            b,
            c)
x = [
    1
    + 2,
    -
    3,
    (4,
     5)[
        1
    ],
    f(
        6,
        c=abs(
            -7
        ),
    ),
    {
        'k':
            8,
        'l': [
            9
            if
            x_on
            else 10
            for x_on
            in (0,
                1)
            if x_on
            < 1
        ],
    },
    {1,
     2},
    not
    True,
    1
    <
    2
    < 3,
    'a'
    in
    'abc'
    and
    f'{1 + 1}'.upper(
    ),
    (lambda
     q:
     q
     * 2)(
        3),
    [1, 2, 3][
        0
        :
        2
    ],
    max([1,
         -5],
        key=
        abs),
]
for (
    i
) in range(
    2
):
    x[
        0
    ] += (
        i
    )
output[
    'A'
] = x[
    0
]
output.red = {
    'B': 1,
    'C':
        input.
        A
}
input.get(
    'A',
    1)
print(
    x,
    output,
    wait_gt(
        'A',
        1,
        timeout=
        1
    ),
    sep=
    ' '
)
]==], [==[
[1] [4, -3, 5, (6, [1, 2], 7), {'k': 8, 'l': [10]}, {1, 2}, False, True, '2', 6, [1, 2], -5] {'signal-B': 1} None
]==] },
  { "one part of a call, wait or loop per line", [==[
n = 0
while (n
       + 1
       < 3):
    n += 1
w = ref(
    output.
    red)
name = 'B'
output.set(
    name + '',
    n
    + 1)
w.set(
    'C',
    5)
print(output, w)
clear(
    w)
print([
    1,
    [k
     for k in 'ab'],
    f'{n!r:>3}',
    (n,
     lambda q:
     q + n)[
        1](
        2),
], (1, 2) == (
    1,
    2))
print(wait_until(
    lambda:
    n > 5,
    timeout=
    2))
h = on_gt(
    'A',
    1,
    lambda s,
    v:
    print(s,
          v))
unhook(
    h)
r, t = 1, 2
del r, t
if (n ==
        2):
    breakpoint()
]==], [==[
[0] {'signal-B': 3, 'signal-C': 5} {'signal-B': 3, 'signal-C': 5}
[0] [1, ['a', 'b'], '  2', 4] True
[2] None
]==] },
  { "statements inside a loop leave the loop alone", [==[
for i in range(2):
    output.A = i
    clear(output); clear(output.red)
    x = clear(output)
    for k in [1, 2]:
        [print, abs][1](k); k; output.red.B += k
        del x; x = [k]; x.pop(); x.clear(); (i, k)
    print(i, k, x, output)
def f():
    for a in 'xy':
        clear(output)
        for b in {'p': 1}: wait()
        print(a, b)
f(); print([f(), wait(1), wait_power()])
]==], [==[
[0] 0 2 [] {'signal-B': 3}
[0] 1 2 [] {'signal-B': 3}
[1] x p
[2] y p
[3] x p
[4] y p
[5] [None, None, True]
]==] },
}
for _, p in ipairs(PROGRAMS) do
  test("results: " .. p[1], function() eq(play(p[2], p[4]), p[3]) end)
end

-- { program, its error }: the line is the one the player has to look at, also when a statement is split
-- over many lines. Only the place is compared: no
-- program can read the text of an error, so it may be written better.
local ERRORS = {
  { "x = 1\ny = max(1,\n        2,\n        'a')\n", "line 2: '>' not supported between 'str' and 'int'" },
  { "x = [1,\n     2,\n     1 // 0,\n     4]\n", "line 3: division by zero" },
  { "d = {'a': 1,\n     'b': [][0],\n     'c': 3}\n", "line 2: list index out of range" },
  { "def f(a, b):\n    return a / b\n\nx = 1\ny = (x +\n     f(1,\n       0) +\n     2)\n", "line 2 in f(): division by zero" },
  { "n = None\ns = ('a' +\n     f'{n + 1}')\n", "line 3: unsupported operand type(s) for +: 'NoneType' and 'int'" },
  { "l = [1, 0]\nx = [1 // v\n     for v in l\n     if v < 5]\n", "line 2: division by zero" },
  { "l = [1, 'a']\nx = [v\n     for v in l\n     if v > 0]\n", "line 4: '>' not supported between 'str' and 'int'" },
  { "x = {k: 1 % k\n     for k in\n     [1, 0]}\n", "line 1: modulo by zero" },
  { "a = 1\nif (a == 1 and\n        a.b == 2):\n    pass\n", "line 3: 'int' object has no attribute 'b'" },
  { "a = [1]\na[5] = (1 +\n        2)\n", "line 2: list index out of range" },
  { "a = (1 + 2 +\n     3 + 'x')\n", "line 2: unsupported operand type(s) for +: 'int' and 'str'" },
  { "while True:\n    x = 5\n\n    # comment\n    del zz\n", "COMPILE 5:9: name 'zz' is never assigned" },
  { "print(1,\n      zz,\n      3)\n", "COMPILE 2:7: name 'zz' is never assigned" },
  { "f = lambda x: (\n    x +\n    'a')\n\n\nf(1)\n", "line 2 in <lambda>(): unsupported operand type(s) for +: 'int' and 'str'" },
  { "l = [3, 'a']\nl.sort(\n    key=lambda v:\n        v + 1)\n", "line 4 in <lambda>(): unsupported operand type(s) for +: 'str' and 'int'" },
  { "x = (1 if 0 else\n     int('q'))\n", "line 2: invalid literal for int(): 'q'" },
  { "for a, b in [(1, 2),\n             (3,)]:\n    pass\n", "line 1: not enough values to unpack (expected 2, got 1)" },
  { "x = 1\nx += (2 +\n      [])\n", "line 2: unsupported operand type(s) for +: 'int' and 'list'" },
  { "def g():\n    l = []\n    l.append(1)\n    return l.pop(\n        7)\n\n\ng()\n", "line 4 in g(): pop index out of range" },
  { "output.A = (1 +\n            2)\noutput['zz-bogus' if 0 else 'B'] = 'text'\n", "line 3: signal values must be numbers, got str" },
  { "output = {'A': 1,\n          'B': 'x'}\n", "line 1: signal values must be numbers, got str" },
  { "wait_gt('A',\n        5,\n        timeout='x')\n", "line 1: timeout must be a number of ticks" },
  { "def h(sig, v):\n    x = v\n    return x + 'a'\non_gt('A',\n      0,\n      h)\nwait(5)\n", "line 3 in h(): unsupported operand type(s) for +: 'int' and 'str'" },
  { "wait_until(lambda:\n           1 // 0)\n", "line 2 in <lambda>(): division by zero" },
  { "def r(n):\n    return r(n + 1)\nr(0)\n", "line 2 in r(): maximum recursion depth exceeded" },
  { "a, b = (1,\n        2,\n        3)\n", "line 1: too many values to unpack (expected 2)" },
  { "x = 5\n\n\nraise_it = x()\n", "line 4: 'int' object is not callable" },
  { "import math\ny = math.sqrt(\n    -1)\n", "line 2: math domain error" },
  { "x = '%s'.format(1)\ny = '{} {}'.format(\n    1)\n", "line 2: replacement index 1 out of range" },
  { "x = {[1]:\n     2}\n", "line 1: unhashable type: 'list'" },
  { "x = [1]\ny = x.pop(1)\n", "line 2: pop index out of range" },
  { "x = [1]\ny = x.pop(-2)\n", "line 2: pop index out of range" },
  { "p, q = 1, 2\ndel (p, q)\n", "COMPILE 2:1: del only works on names and items, e.g. del d[key]" },
  { "class_ = 1; x = 2; y = 1 // 0; z = 3\n", "line 1: division by zero" },
}
test("errors: the line, also in statements over many lines", function()
  for _, c in ipairs(ERRORS) do
    local prog, e = compiler.compile(c[1], T.resolve)
    if prog then e = T.run(c[1], { inputs = { red = { ["virtual:signal-A"] = 1 } }, ticks = 10 }).error end
    local function place(s) return s:match("^COMPILE %d+:%d+") or s:match("^line %d+[^:]*:") end
    eq(place((prog and "" or "COMPILE ") .. tostring(e)), assert(place(c[2])), c[1] .. "\n" .. tostring(e))
  end
end)

-- wait_lte, wait_gte, on_lte and on_gte came after 1.3.2. Programs that use the names must keep working.
test("results: modules, functions and variables called like the or-equal waits and handlers", function()
  local own = "v = 3\ndef f(x=1):\n    return x + v\n"
  local uses = "import NAME\nfrom NAME import f as g\nNAME.v += 1\ndef both(): return NAME.f() + g(2) + NAME.v\n"
  for _, name in ipairs({ "wait_lte", "wait_gte", "on_lte", "on_gte", "on_timer" }) do
    local function check(src, want, lib)
      lib = lib or { [name] = own, uses = uses:gsub("NAME", name), ["shared." .. name] = own,
        fn = "def " .. name .. "(a, b):\n    return a * b\n", var = name .. " = 8\n" }
      eq(play((src:gsub("NAME", name)), nil, function(m) return lib[m] end), want, name)
    end
    check("import NAME\nNAME.v = 7\nprint(NAME.v, NAME.f(), NAME.f(x=2), [NAME.f(i) for i in range(2)])\n", "[0] 7 8 9 [7, 8]\n")
    check("import NAME as m\nprint(m.v, m.f())\n", "[0] 3 4\n")
    check("import uses as NAME\nprint(NAME.both())\n", "[0] 15\n")
    check("import uses\nimport NAME\nprint(uses.both(), NAME.v)\n", "[0] 15 4\n")
    check("import shared.NAME\nfrom shared import NAME\nprint(shared.NAME.v, NAME.f())\n", "[0] 3 4\n")
    check("from fn import NAME\nprint(NAME(3, 4), [g(2, 5) for g in [NAME]])\n", "[0] 12 [10]\n")
    check("from var import NAME\nprint(NAME + 1)\n", "[0] 9\n")
    check("import fn, var\nprint(fn.NAME(3, 4), var.NAME)\n", "[0] 12 8\n")
    check("def NAME(a, b=2):\n    return a - b\nprint(NAME(9), NAME(b=1, a=3))\n", "[0] 7 2\n")
    check("def p(NAME): return NAME(5)\nNAME = 4\nprint(p(lambda x: x * 2), NAME)\n", "[0] 10 4\n")
  end
end)

test("results: the or-equal waits and handlers in a module", function()
  local lib = { m = "def full(s, n): return wait_gte(s, n)\ndef low(s, n, f): return on_lte(s, n, f)\n" }
  eq(play("import m\nm.low('A', 0, print)\nprint(m.full('A', 5), m.full(ref(input.red.A), 5))\nwait(3)\nunhook()\n",
    { [2] = { red = { A = 5 } }, [4] = { red = {} } }, function(name) return lib[name] end),
    "[1] signal-A 0\n[2] ('signal-A', 5) ('signal-A', 5)\n[4] signal-A 0\n")
end)

-- A builtin whose name a program may use for its own things stays the builtin in the libraries it imports.
-- The program has to compile to what it compiles to when its own name is zz. (Up to 1.3.2 the
-- library got the program's own function or variable, see tests/approved.lua.)
test("results: a program's own names don't replace the builtins in its libraries", function()
  local uses = { wait_lte = "NAME('A', 9)", wait_gte = "NAME('A', 0)", unhook = "[NAME(), NAME]", quality_of = "[NAME('A'), NAME]",
    ref = "NAME(input.red.A) + 1", breakpoint = "NAME()", random = "NAME.randint(1, 5)", ANY_SIGNAL = "wait_neq(NAME, 0)",
    EVERY_SIGNAL = "wait_neq(NAME, 0)", on_change = "NAME(print)", on_signal = "NAME('A', print)", on_any = "NAME('A', print)",
    on_power = "NAME(cls)", on_empty = "NAME(cls)", on_nonempty = "NAME(print)", on_timer = "NAME(1, cls)" }
  for _, k in ipairs({ "lt", "gt", "lte", "gte", "eq", "neq" }) do uses["on_" .. k] = "NAME('A', 1, print)" end
  local mains = {
    ["a def"] = "def NAME(a=1, b=2, c=3):\n    return 7\nprint(NAME(2), NAME)\n",
    ["a variable"] = "NAME = 5\nprint(NAME)\n",
    ["a variable with a function"] = "NAME = lambda a, b: 7\nNAME(1, 2)\n",
    ["a loop variable"] = "for NAME in range(2): print(NAME)\n",
    ["a variable set in a function"] = "def s():\n    global NAME\n    NAME = 5\ns()\nprint(NAME)\n",
    ["an imported variable"] = "from other import v as NAME\nprint(NAME)\n",
    ["an imported function"] = "from other import g as NAME\nprint(NAME(2))\n",
    ["an imported module"] = "import other as NAME\nprint(NAME.g(2))\n",
  }
  local libs = {
    "x = USE\n", "def f(): return USE\nx = f()\n", "def f(a=USE): return a\nx = [f(), f]\n", "x = lambda: USE\nx()\n",
    "def f(a=lambda: USE):\n    k = 1\n    return [a(), (lambda: [k, USE])()]\nx = f()\n", "x = [USE for i in range(2) if i or USE]\n",
  }
  local n, bad = 0, {}
  for name, use in pairs(uses) do
    for what, main in pairs(mains) do
      for _, lib in ipairs(libs) do
        local source = lib:gsub("USE", (use:gsub("NAME", name)))
        local modules = { lib = source, ["shared.lib"] = source, mid = "from lib import x as y\nx = y\n", other = "v = 3\ndef g(a): return a\n" }
        for _, import in ipairs({ { "import lib\n", "" }, { "", "import lib\n" }, { "from lib import x\n", "" }, { "import mid\n", "" },
            { "import shared.lib\n", "" } }) do
          local function build(own)
            local prog, e = compiler.compile(import[1] .. main:gsub("NAME", own) .. import[2], T.resolve,
              { modules = function(m) return modules[m] end })
            if not prog then return nil, e end
            for i, v in ipairs(prog.var_names) do if v == own then prog.var_names[i] = "zz" end end
            for _, f in ipairs(prog.functions) do if f.name == own then f.name = "zz" end end
            return T.World.serialize({ prog.code, prog.lines, prog.consts, prog.functions, prog.var_names, prog.uses_refs or false })
          end
          local got, e = build(name)
          if got or not e:find("can't import as", 1, true) then
            n = n + 1
            if got ~= assert(build("zz")) then bad[name .. ": " .. what .. (got and "" or " (doesn't compile)")] = true end
          else
            assert(what == "an imported function" or what == "an imported module", e)
          end
        end
      end
    end
  end
  eq(table.concat(T.World.sorted_keys(bad), "\n"), "")
  assert(n > 3500, n)
end)

test("results: a library keeps its own names, and the builtins, when the program has the same names", function()
  local lib = { uses = "def f(): return [quality_of('A'), wait_gte('A', 5), on_gt('A', 1, print) > 0, unhook(), ref(input.red.A) + 1]\n",
    own = "def quality_of(x): return x * 2\nunhook = 3\ndef f(): return [quality_of(4), unhook]\n",
    dels = "def f():\n    del unhook\n" }
  local function check(src, want)
    eq(play(src, { [0] = { red = { A = 5 } } }, function(name) return lib[name] end), want, src)
  end
  local own = "def quality_of(x): return 'mine'\ndef wait_gte(a, b): return 'mine'\ndef on_gt(a, b, c): return -1\ndef ref(x): return -1\n"
  check("import uses, own\n" .. own .. "print(unhook())\nunhook = 7\nprint(uses.f(), own.f())\n"
    .. "print(quality_of(1), wait_gte(1, 2), on_gt(1, 2, 3), ref(1), unhook)\n",
    "[0] None\n[0] ['normal', ('signal-A', 5), True, None, 6] [8, 3]\n[0] mine mine -1 -1 7\n")
  -- a library that needs the program's own function gets the builtin
  lib.needs = "def f(): return on_gt(1, 2)\n"
  check("import needs\ndef on_gt(a, b): return a\nneeds.f()\n", "compile error: 1:1: in needs, line 1:17: on_gt() takes a signal name"
    .. " and a value (plus optional wire), then a handler function\n")
  -- a library can't delete the program's variable either
  check("import dels\nunhook = 7\ndels.f()\n", "compile error: 1:1: in dels, line 2:9: name 'unhook' is never assigned\n")
end)

-- What a library calls the parameters and variables in its functions has nothing to do with the program's
-- functions. Up to 1.3.2, such a library didn't compile.
test("results: a library's parameters and local variables can be called like the program's functions", function()
  -- each prints or returns something that shows which low it used (the program's low() gives 'program')
  local libs = {
    { "def f(low): return low\n", "f(4)", "4" },
    { "def f(low): return low\n", "f(low=4)", "4" },
    { "def f(a, low=3): return a + low\n", "[f(1), f(1, 1), f(1, low=2), [g(5) for g in [f]]]", "[4, 2, 3, [8]]" },
    { "def f(low): return low(4)\n", "f(lambda x: x * 2)", "8" },
    { "def f(xs): return sorted(xs, key=lambda low: -low)\n", "f([1, 3, 2])", "[3, 2, 1]" },
    { "g = lambda low: low + 1\ndef f(a, g=lambda low: low * 2): return [g(a), (lambda: a)()]\n", "[f(3), m.g(1)]", "[[6, 3], 2]" },
    { "def f():\n    low = 1\n    low += 2\n    return [low, (lambda: low)(), (lambda x: low + x)(1)]\n", "f()", "[3, 3, 4]" },
    { "def f():\n    low = lambda: 5\n    return low()\n", "f()", "5" },
    { "def f():\n    t = 0\n    for low in range(4): t += low\n    return [t, low]\n", "f()", "[6, 3]" },
    { "def f(): return [[low for low in 'ab'], {low: 1 for low in 'c'}, {low for low in [2]}, low]\n", "f()", "[['a', 'b'], {'c': 1}, {2}, 2]" },
    { "def f():\n    a, low = 1, 2\n    [low, (b, c)] = [low + 1, (4, 5)]\n    for i, low in [(low, 9)]: pass\n    return [a, i, low, b, c]\n", "f()", "[1, 3, 9, 4, 5]" },
    { "def f():\n    low = [1, 2]\n    low[0] = 7\n    del low[1]\n    x = low\n    del low\n    low = 'new'\n    return [x, low]\n", "f()", "[[7], 'new']" },
    { "x = (lambda low: [low for low in low])('ab')\ndef f(a=[low for low in 'cd']): return a + x\n", "f()", "['c', 'd', 'a', 'b']" },
    { "def low(): return 'library'\ndef f(low): return low\ndef g(): return low()\n", "[f(1), m.g(), m.low()]", "[1, 'library', 'library']" },
    { "low = 6\ndef f():\n    global low\n    low += 1\n    return low\n", "[f(), m.low]", "[7, 7]" },
  }
  local mains = { "import m\nDEF", "DEFimport m\n", "import m as z\nimport m\nDEF", "import mid\nDEFimport m\n",
    "from shared import m\nDEF", "import m\nimport other\nDEF" }
  for _, c in ipairs(libs) do
    local src, call, want = c[1], c[2], c[3]
    for _, main in ipairs(mains) do
      for _, def in ipairs({ "def low(a=0): return 'program'\n", "low = 'program'\n", "from other import v as low\n" }) do
        local modules = { m = src, ["shared.m"] = src, mid = "from m import f\nimport other\ndef low(): return 0\ndef h(low): return low\n",
          other = "v = 'program'\ndef low(): return 'other'\ndef k(low): return low\n" }
        local program = main:gsub("DEF", def) .. "from " .. (main:find("shared") and "shared.m" or "m") .. " import f\n"
          .. "print(" .. call .. ")\nprint(low" .. (def:find("^def") and "()" or "") .. ")\n"
        eq(play(program, nil, function(name) return modules[name] end), "[0] " .. want .. "\n[0] program\n", program .. "with m:\n" .. src)
      end
    end
  end
end)

-- (up to 1.3.2 a library stopped with "name 'm.unhook' is not defined yet", see tests/approved.lua)
test("results: unhook and quality_of are the builtins until they are assigned, in a library too", function()
  local lib = "a = [unhook(), quality_of('A'), unhook, [quality_of][0]('B')]\ndef f(): return [unhook, quality_of]\nb = f()\n"
    .. "unhook = 5\nquality_of = lambda s: 'mine'\nc = [unhook, quality_of('A'), f()[0]]\n"
  local before = "[None, 'normal', <built-in function unhook>, 'normal'] [<built-in function unhook>, <built-in function quality_of>]"
  local want = "[0] " .. before .. " [5, 'mine', 5]\n"
  local modules = { m = lib, ["shared.m"] = lib, mid = "import m\nfrom m import a, b, c\n" }
  local function said(src) return play(src, nil, function(name) return modules[name] end) end
  eq(said(lib .. "print(a, b, c)\n"), want, "one program:")
  for _, src in ipairs({ "import m\nprint(m.a, m.b, m.c)\n", "import m as z\nprint(z.a, z.b, z.c)\n",
      "from m import a, b, c\nprint(a, b, c)\n", "import shared.m\nprint(shared.m.a, shared.m.b, shared.m.c)\n",
      "from shared import m\nprint(m.a, m.b, m.c)\n", "import mid\nprint(mid.a, mid.b, mid.c)\n",
      "import m\ndef unhook(): return 1\nquality_of = 2\nprint(m.a, m.b, m.c)\n" }) do
    eq(said(src), want, src)
  end
  -- the variable is the library's own
  eq(said("from m import unhook as u\nimport m\nprint(u, m.unhook, unhook())\n"), "[0] 5 5 None\n")
  -- other names are still an error
  modules.k = "print(k)\nk = 1\n"
  eq(said("import k\n"), "[0] error: line 1 of k: name 'k.k' is not defined yet\n")
end)

test("errors: a parameter or variable called like a function, and the names in errors", function()
  -- within one program it is still an error, in the same place
  for src, want in pairs({
    ["def low(): pass\n\ndef f(a, low): pass\n"] = "3:10: 'low' can't be used as a parameter name",
    ["def low(): pass\nx = lambda low: 1\n"] = "2:12: 'low' can't be used as a parameter name",
    ["def low(): pass\ndef f():\n    low = 1\n"] = "3:5: 'low' is a function; call it with low(...)",
    ["def low(): pass\ndef f():\n    for low in 'a': pass\n"] = "3:9: 'low' is a function; call it with low(...)",
    ["def low(): pass\ndef f(): return [low for low in 'a']\n"] = "2:26: 'low' is a function; call it with low(...)",
    ["import m\ndef low(): pass\ndef f(low): pass\n"] = "3:7: 'low' can't be used as a parameter name",
  }) do
    local prog, e = compiler.compile(src, T.resolve, { modules = function() return "x = 1\n" end })
    eq(prog, nil, src)
    eq(e, want, src)
  end
  local function said(lib, call)
    return play("import m\ndef low(): return 1\n" .. call .. "\n", nil, function() return lib end)
  end
  -- a builtin's name is still not free, and errors have the name as it was written
  eq(said("def f(max): return max\n", "m.f(1)"), "compile error: 1:1: in m, line 1:7: 'max' can't be used as a parameter name\n")
  eq(said("def f(): return low\n", "m.f()"), "compile error: 1:1: in m, line 1:17: name 'low' is never assigned\n")
  eq(said("def f(low): return low\n", "m.f(lo=1)"), "compile error: 3:5: m.f() got an unexpected keyword argument 'lo'\n")
  eq(said("def f(low): return low\n", "m.f()"), "compile error: 3:3: m.f() missing argument 'low'\n")
  eq(said("def f(a):\n    if a: low = 1\n    return low\n", "m.f(0)"),
    "[0] error: line 3 of m in m.f(): local variable 'low' used before it was assigned\n")
  local prog = assert(compiler.compile("import m\ndef low(): return 1\nm.f(2)\n", T.resolve,
    { modules = function() return "def f(low):\n    k = low\n    return k\n" end }))
  for _, f in ipairs(prog.functions) do -- (the Debug pane shows these)
    if f.name == "m.f" then eq(table.concat(f.local_names, " "), "low k") end
  end
end)

test("results: names passed on by one module to another", function()
  local lib = {
    base = "count = 0\ndef bump(n=1):\n    global count\n    count += n\n    return count\nLIMIT = 7\ndouble = lambda x: x * 2\n",
    middle = "from base import bump, LIMIT, double as twice\nimport base as b\nfrom base import bump as add\n"
      .. "def both():\n    return bump() + b.bump(2)\n",
    top = "from middle import twice, both, add\nimport middle\nx = middle.LIMIT + 1\n",
  }
  eq(play([==[
from middle import bump, LIMIT, twice, both
from top import add, twice as t, x
import middle, top
import base
print(bump(), LIMIT, twice(4), both(), add(5), t(1), x)
print(middle.bump(), middle.twice(3), middle.add(), top.both(), top.x, base.count)
fs = [bump, twice, middle.both, base.bump]
print([f(1) for f in fs[:2]], fs[2](), fs[3](), base.LIMIT, type(bump))
base.count = 100
print(add(), base.count, sorted([3, 1], key=twice))
]==], nil, function(name) return lib[name] end), [==[
[0] 1 7 8 6 9 2 8
[0] 10 6 11 26 8 14
[0] [15, 2] 34 19 7 function
[0] 101 101 [1, 3]
]==])
end)
