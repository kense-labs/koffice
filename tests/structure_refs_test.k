import std;
import koffice_xlsx;

fn test_structural_formula_references_distinguish_literals_functions_and_owners() {
    let edit = xlsx_ops::AxisShift { rows:true,start:2,count:2,insert:true };
    let src = "IF(LOG10(A2)>1,\"A2\",SUM(A$5:$A2,Sheet1!A2,'Sheet 1'!A2,[1]Sheet1!A2,Sales[A2],$2:$4,A:C))";
    var out: u8[>..] = [];
    assert(xlsx_ops::structure_formula(src,"Sheet1",true,edit,out));
    assert(out[..] == "IF(LOG10(A4)>1,\"A2\",SUM(A$7:$A4,Sheet1!A4,'Sheet 1'!A2,[1]Sheet1!A2,Sales[A2],$4:$6,A:C))");
    out.clear();
    assert(xlsx_ops::structure_formula("A2+'O''Brien'!A2+Other!A2","O'Brien",false,edit,out));
    assert(out[..] == "A2+'O''Brien'!A4+Other!A2");
    out.clear();
    assert(!xlsx_ops::structure_formula("SUM(Sheet1:Sheet2!A2)","Sheet1",true,edit,out));
    assert(!xlsx_ops::structure_formula("A1048576","Sheet1",true,edit,out));
}

fn test_structural_delete_range_shrinks_and_preserves_direction() {
    let edit = xlsx_ops::AxisShift { rows:false,start:2,count:2,insert:false };
    let src = "SUM(A1:D1,F1:B1,B2:C3,C$7,$B:C,$D:$D,1:5,Other!D4,Sheet1!B1)";
    var out: u8[>..] = [];
    assert(xlsx_ops::structure_formula(src,"Sheet1",true,edit,out));
    assert(out[..] == "SUM(A1:B1,D1:B1,#REF!,#REF!,#REF!,$B:$B,1:5,Other!D4,Sheet1!#REF!)");
}
