import std;
import koffice_formula;

fn test_formula_syntax_checks_unused_branches_and_unicode_offsets() {
    var branch = formula::Syntax { .. };
    assert(!formula::check_syntax("IF(1,A1,1+)",branch));
    assert(branch.offset == 10);
    var text = formula::Syntax { .. };
    assert(!formula::check_syntax("\"世界\"+",text));
    assert(text.offset == 9 && text.character == 5);
    var valid = formula::Syntax { .. };
    assert(formula::check_syntax("SUM('Q 1'!A1,B:B,1:3)",valid));
}

fn test_formula_syntax_bounds_input_and_nesting() {
    var nested: u8[>..] = [];
    for i in 150 { nested.push('('); }
    nested.push('1');
    for i in 150 { nested.push(')'); }
    var depth = formula::Syntax { .. };
    assert(!formula::check_syntax(nested[..],depth));
    var long_name: u8[>..] = [];
    for i in 8193 { long_name.push('x'); }
    var length = formula::Syntax { .. };
    assert(!formula::check_syntax(long_name[..],length));
    assert(length.offset == 8193);
}
