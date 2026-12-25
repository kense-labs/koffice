import std;
import koffice_geometry;

fn test_geometry_align_and_smart_snap_guides() {
    let b = geom::ElementBox { id: 1, x: 10.0, y: 20.0, w: 20.0, h: 10.0 };
    let centered = geom::align_to_slide(b, geom::ALIGN_CENTER);
    assert(centered.x == 40.0);
    let bottom = geom::align_to_slide(b, geom::ALIGN_BOTTOM);
    assert(bottom.y == 90.0);

    var elems: geom::ElementBox[>..] = [];
    elems.push(geom::ElementBox { id: 1, x: 39.2, y: 19.5, w: 20.0, h: 10.0 }); // center x = 49.2 (within 1.5 of slide center 50.0)
    elems.push(geom::ElementBox { id: 2, x: 10.0, y: 20.0, w: 15.0, h: 10.0 }); // top y = 20.0 (within 1.5 of 19.5)

    var snapped = geom::ElementBox { .. };
    var guides: geom::SnapGuide[>..] = [];
    assert(geom::snap_move(elems[..], 1, 1.5, 1.5, snapped, guides));
    assert(snapped.x == 40.0);
    assert(snapped.y == 20.0);
    assert(guides.len == 2);
    assert(guides[0].axis == geom::AXIS_X && guides[0].source == geom::SRC_SLIDE && guides[0].position == 50.0);
    assert(guides[1].axis == geom::AXIS_Y && guides[1].source == geom::SRC_ELEMENT && guides[1].target_id == 2);
}
