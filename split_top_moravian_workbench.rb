# Split-Top Moravian Workbench Generator
# SketchUp Ruby API script — creates groups for slabs, tray, gap stop, stretchers, legs,
# registration pins, and performs underside joinery cuts (holes + expansion slots).
#
# Notes:
# - Dimensions are in inches (SketchUp's internal unit).
# - Boolean subtract operations (holes/slots + tray cavity) require Solid Tools
#   (typically SketchUp Pro). The script will still build the geometry without cuts
#   if Solid Tools aren't available.

module SplitTopMoravianWorkbench
  extend self

  # ----------------------------
  # Dimensional constants
  # ----------------------------
  TOTAL_LEN        = 50.0.inch
  SLAB_THICK       = 3.5.inch
  BENCH_TOP_Z      = 34.0.inch
  SLAB_BOTTOM_Z    = BENCH_TOP_Z - SLAB_THICK

  SLAB_A_W         = 7.5.inch
  SLAB_B_W         = 6.75.inch
  GAP_W            = 0.75.inch

  TRAY_WELL_W      = 6.0.inch
  GAP_STOP_W       = 0.75.inch
  GAP_STOP_T       = 0.75.inch  # Assumed (not specified). Sits flush with bench top.

  TOP_STRETCHER_X  = 3.0.inch
  TOP_STRETCHER_Z  = 3.0.inch
  TOP_STRETCHER_Y  = (SLAB_A_W + GAP_W + SLAB_B_W) # = 15"

  LEG_SIZE         = 3.0.inch
  LEG_OVERSHOOT    = 40.0.inch  # Long enough so tilted legs always cross Z=0 for clipping

  LONG_STRETCH_X   = 1.5.inch
  LONG_STRETCH_Z   = 3.0.inch
  LONG_STRETCH_H   = 10.0.inch  # Bottom of long stretcher is 10" above floor

  PIN_DIA          = 0.75.inch
  PIN_RAD          = PIN_DIA / 2.0
  PIN_H            = 1.5.inch

  # Leg angles
  SPLAY_ANGLE      = 15.degrees  # lateral splay (about X axis -> leans in Y)
  RAKE_ANGLE       = 10.degrees  # longitudinal rake (about Y axis -> leans in X)

  # Small tolerances
  EPS              = 0.001.inch

  ORIGIN = Geom::Point3d.new(0, 0, 0)

  # ----------------------------
  # Helpers
  # ----------------------------
  def add_box(ents, origin, dx, dy, dz)
    p0 = origin
    p1 = Geom::Point3d.new(origin.x + dx, origin.y,       origin.z)
    p2 = Geom::Point3d.new(origin.x + dx, origin.y + dy,  origin.z)
    p3 = Geom::Point3d.new(origin.x,      origin.y + dy,  origin.z)
    face = ents.add_face(p0, p1, p2, p3)
    face.reverse! if face.normal.z < 0
    face.pushpull(dz)
    face
  end

  def add_cylinder(ents, center, radius, height, normal = Z_AXIS, segments = 24)
    circle = ents.add_circle(center, normal, radius, segments)
    face = ents.add_face(circle)
    face.reverse! if face.normal.dot(normal) < 0
    face.pushpull(height)
    face
  end

  def erase_all(entities_collection)
    entities_collection.erase_entities(entities_collection.to_a)
  end

  # Boolean subtract wrapper (works only if Solid Tools available)
  def solid_subtract!(target_group, cutter_group)
    return false unless target_group.respond_to?(:subtract)
    begin
      target_group.subtract(cutter_group)
      true
    rescue
      false
    end
  end

  # ----------------------------
  # Leg clipping math (flat bottoms at Z=0)
  # ----------------------------
  # We create a long, straight leg (via pushpull), then apply compound rotations.
  # That makes the leg axis tilt, but the bottom face becomes angled.
  #
  # To "clip" the leg so it sits flat on the ground plane (Z=0), we rebuild the leg
  # as a frustum whose bottom vertices are the intersections of the four long edges
  # with the plane Z=0 in WORLD coordinates.
  #
  # Compound angles:
  # - Splay: rotation about X-axis (tilts in the Y–Z plane)
  # - Rake : rotation about Y-axis (tilts in the X–Z plane)
  #
  # Since rotations don't commute, the order matters. Here we apply:
  #   p' = Translate * (Rake about Y) * (Splay about X) * p
  #
  # Signs vary per leg so they "lean out" from the bench center in both directions.
  def rebuild_leg_with_flat_bottom!(leg_group, leg_size, leg_overshoot)
    t = leg_group.transformation
    inv = t.inverse

    # Local top corners (top face is at z=0 in local coords)
    top = [
      Geom::Point3d.new(0,        0,        0),
      Geom::Point3d.new(leg_size, 0,        0),
      Geom::Point3d.new(leg_size, leg_size, 0),
      Geom::Point3d.new(0,        leg_size, 0)
    ]

    # Local bottom corners before clipping
    bot_raw = top.map { |pt| Geom::Point3d.new(pt.x, pt.y, -leg_overshoot) }

    # Intersect each corner edge with world plane Z=0
    bot_clipped_local = []
    4.times do |i|
      p_top_w = top[i].transform(t)
      p_bot_w = bot_raw[i].transform(t)

      dz = p_bot_w.z - p_top_w.z
      if dz.abs < EPS
        # Degenerate (shouldn't happen); fall back to raw bottom
        bot_clipped_local << bot_raw[i]
        next
      end

      # Solve for t such that z=0: p = p_top + u*(p_bot - p_top)
      u = (0.0 - p_top_w.z) / dz

      # Clamp just in case numeric issues
      u = [[u, 0.0].max, 1.0].min

      p_int_w = Geom::Point3d.new(
        p_top_w.x + (p_bot_w.x - p_top_w.x) * u,
        p_top_w.y + (p_bot_w.y - p_top_w.y) * u,
        0.0
      )

      bot_clipped_local << p_int_w.transform(inv)
    end

    # Rebuild geometry inside the group (keeps group transform intact)
    ents = leg_group.entities
    erase_all(ents)

    # Top face
    top_face = ents.add_face(top)
    top_face.reverse! if top_face.normal.z < 0

    # Side faces (quads)
    4.times do |i|
      j = (i + 1) % 4
      f = ents.add_face(top[i], top[j], bot_clipped_local[j], bot_clipped_local[i])
      # Ensure outward orientation (not strictly necessary, but helps)
      f.reverse! if f.normal.dot(Z_AXIS) > 0 && f.area < 0
    end

    # Bottom face (reverse order to get outward normal)
    bottom_face = ents.add_face(bot_clipped_local.reverse)
    bottom_face.reverse! if bottom_face.normal.z > 0

    leg_group
  end

  # ----------------------------
  # Builders
  # ----------------------------
  def build_slab_group(model, name, origin, length_x, width_y, thick_z)
    g = model.active_entities.add_group
    g.name = name
    add_box(g.entities, origin, length_x, width_y, thick_z)
    g
  end

  def build_top_stretcher(model, name, origin_world)
    g = model.active_entities.add_group
    g.name = name

    # Build at local origin, then place in world
    add_box(g.entities, ORIGIN, TOP_STRETCHER_X, TOP_STRETCHER_Y, TOP_STRETCHER_Z)
    g.transform!(Geom::Transformation.translation(origin_world))

    # Add two pins on top of this stretcher (in stretcher local coords)
    # Pin centers in Y correspond to slab A and slab B centers.
    y_a = SLAB_A_W / 2.0
    y_b = (SLAB_A_W + GAP_W) + (SLAB_B_W / 2.0)

    x_center = TOP_STRETCHER_X / 2.0
    z_top = TOP_STRETCHER_Z

    # Pins are part of the stretcher group geometry
    add_cylinder(g.entities, Geom::Point3d.new(x_center, y_a, z_top), PIN_RAD, PIN_H, Z_AXIS)
    add_cylinder(g.entities, Geom::Point3d.new(x_center, y_b, z_top), PIN_RAD, PIN_H, Z_AXIS)

    g
  end

  def build_long_stretcher(model, name, origin, length_x)
    g = model.active_entities.add_group
    g.name = name
    add_box(g.entities, ORIGIN, length_x, LONG_STRETCH_X, LONG_STRETCH_Z)
    g.transform!(Geom::Transformation.translation(origin))
    g
  end

  def build_leg(model, name, top_point_world, splay_sign, rake_sign)
    g = model.active_entities.add_group
    g.name = name

    # Create a straight leg (vertical prism) using pushpull (requirement).
    add_box(g.entities, ORIGIN, LEG_SIZE, LEG_SIZE, 0) # make face at z=0...
    # The "add_box" above pushpulls; but dz=0 makes nothing. So do a proper face + pushpull:
    ents = g.entities
    erase_all(ents)
    face = ents.add_face(
      Geom::Point3d.new(0,        0,        0),
      Geom::Point3d.new(LEG_SIZE, 0,        0),
      Geom::Point3d.new(LEG_SIZE, LEG_SIZE, 0),
      Geom::Point3d.new(0,        LEG_SIZE, 0)
    )
    face.reverse! if face.normal.z < 0
    face.pushpull(-LEG_OVERSHOOT)

    # Compound-angle transform:
    # - Splay about X: leans leg in +/-Y
    # - Rake  about Y: leans leg in +/-X
    #
    # Order used: Translate * Rake(Y) * Splay(X)
    # (rightmost applied first to points).
    rot_splay = Geom::Transformation.rotation(ORIGIN, X_AXIS, SPLAY_ANGLE * splay_sign)
    rot_rake  = Geom::Transformation.rotation(ORIGIN, Y_AXIS, RAKE_ANGLE  * rake_sign)
    tr        = Geom::Transformation.translation(top_point_world)

    g.transform!(tr * rot_rake * rot_splay)

    # Clip/rebuild so the bottom is flat on Z=0
    rebuild_leg_with_flat_bottom!(g, LEG_SIZE, LEG_OVERSHOOT)

    g
  end

  def build_tray(model, name, origin, length_x, width_y, thick_z)
    # Build a "well" by subtracting an inner cavity from an outer box.
    outer = model.active_entities.add_group
    outer.name = name

    add_box(outer.entities, origin, length_x, width_y, thick_z)

    # Inner cavity assumptions:
    wall = 0.75.inch
    bottom = 0.75.inch
    inner_len = length_x
    inner_w   = [width_y - 2.0 * wall, 0].max
    inner_h   = [thick_z - bottom, 0].max

    if inner_w > 0 && inner_h > 0
      cutter = model.active_entities.add_group
      cutter.name = "#{name} (cavity cutter)"

      inner_origin = Geom::Point3d.new(origin.x, origin.y + wall, origin.z + bottom)
      add_box(cutter.entities, inner_origin, inner_len, inner_w, inner_h)

      # Subtract cavity if possible, then remove cutter either way
      solid_subtract!(outer, cutter)
      cutter.erase!
    end

    outer
  end

  # Joinery cutters for slabs (holes and slots)
  def cut_joinery!(model, slab_a, slab_b, stretcher_world_xs)
    # Pin X centers are at stretcher_x + (TOP_STRETCHER_X/2)
    pin_xs = stretcher_world_xs.map { |sx| sx + (TOP_STRETCHER_X / 2.0) }

    # Centers in Y for slabs
    y_a = SLAB_A_W / 2.0
    y_b = (SLAB_A_W + GAP_W) + (SLAB_B_W / 2.0)

    # Cut depth (into slab from underside)
    cut_h = 2.0.inch
    z0 = SLAB_BOTTOM_Z - 0.05.inch

    # --- Slab A: two 3/4" holes on underside ---
    hole_cutters = []
    pin_xs.each_with_index do |x, idx|
      c = model.active_entities.add_group
      c.name = "Slab A Hole Cutter #{idx+1}"
      add_cylinder(c.entities, Geom::Point3d.new(x, y_a, z0), PIN_RAD, cut_h, Z_AXIS)
      hole_cutters << c
    end

    hole_cutters.each { |c| solid_subtract!(slab_a, c) }
    hole_cutters.each { |c| c.erase! }

    # --- Slab B: two 1.25" long x 0.75" wide expansion slots on underside ---
    slot_len = 1.25.inch
    slot_w   = 0.75.inch

    slot_cutters = []
    pin_xs.each_with_index do |x, idx|
      c = model.active_entities.add_group
      c.name = "Slab B Slot Cutter #{idx+1}"

      x0 = x - slot_len / 2.0
      y0 = y_b - slot_w   / 2.0

      add_box(c.entities, Geom::Point3d.new(x0, y0, z0), slot_len, slot_w, cut_h)
      slot_cutters << c
    end

    slot_cutters.each { |c| solid_subtract!(slab_b, c) }
    slot_cutters.each { |c| c.erase! }
  end

  # ----------------------------
  # Main build
  # ----------------------------
  def build
    model = Sketchup.active_model
    ents  = model.active_entities

    model.start_operation("Split-Top Moravian Workbench", true)

    # ----------------------------
    # Slabs + gap stop + tray
    # ----------------------------
    # Slab A at (0,0,SLAB_BOTTOM_Z)
    slab_a = build_slab_group(
      model, "Slab A",
      Geom::Point3d.new(0, 0, SLAB_BOTTOM_Z),
      TOTAL_LEN, SLAB_A_W, SLAB_THICK
    )

    # Slab B offset on Green (Y) axis by (Slab A width + gap)
    slab_b_y = SLAB_A_W + GAP_W
    slab_b = build_slab_group(
      model, "Slab B",
      Geom::Point3d.new(0, slab_b_y, SLAB_BOTTOM_Z),
      TOTAL_LEN, SLAB_B_W, SLAB_THICK
    )

    # Gap Stop sits in the gap, flush to top (assumed thickness GAP_STOP_T)
    gap_stop = build_slab_group(
      model, "Gap Stop",
      Geom::Point3d.new(0, SLAB_A_W, BENCH_TOP_Z - GAP_STOP_T),
      TOTAL_LEN, GAP_STOP_W, GAP_STOP_T
    )

    # Tool Tray attached to back of Slab B
    tray_y = slab_b_y + SLAB_B_W
    tray = build_tray(
      model, "Tool Tray",
      Geom::Point3d.new(0, tray_y, SLAB_BOTTOM_Z),
      TOTAL_LEN, TRAY_WELL_W, SLAB_THICK
    )

    # ----------------------------
    # Top Stretchers (2) with pins
    # ----------------------------
    stretcher_z = SLAB_BOTTOM_Z - TOP_STRETCHER_Z
    inset_x = 5.0.inch

    stretcher1_x = inset_x
    stretcher2_x = TOTAL_LEN - inset_x - TOP_STRETCHER_X

    top_stretcher_1 = build_top_stretcher(
      model, "Top Stretcher Left",
      Geom::Point3d.new(stretcher1_x, 0, stretcher_z)
    )

    top_stretcher_2 = build_top_stretcher(
      model, "Top Stretcher Right",
      Geom::Point3d.new(stretcher2_x, 0, stretcher_z)
    )

    # ----------------------------
    # Legs (4) with compound angles + ground clipping
    # ----------------------------
    # Leg top Z is at underside of top stretchers
    leg_top_z = stretcher_z

    # Bench "base" width under slabs (not including tray)
    base_width = TOP_STRETCHER_Y # = 15"
    back_leg_y = base_width - LEG_SIZE
    front_leg_y = 0.0

    # Signs chosen so legs splay outward away from the center:
    # - front legs splay toward -Y, back legs splay toward +Y
    # - left legs rake toward -X, right legs rake toward +X
    legs = []
    legs << build_leg(model, "Leg Front Left",
      Geom::Point3d.new(stretcher1_x, front_leg_y, leg_top_z),
      -1.0, -1.0
    )
    legs << build_leg(model, "Leg Back Left",
      Geom::Point3d.new(stretcher1_x, back_leg_y, leg_top_z),
      +1.0, -1.0
    )
    legs << build_leg(model, "Leg Front Right",
      Geom::Point3d.new(stretcher2_x, front_leg_y, leg_top_z),
      -1.0, +1.0
    )
    legs << build_leg(model, "Leg Back Right",
      Geom::Point3d.new(stretcher2_x, back_leg_y, leg_top_z),
      +1.0, +1.0
    )

    # ----------------------------
    # Long stretchers (front + back), 10" above floor
    # ----------------------------
    span_x = (stretcher2_x) - (stretcher1_x + LEG_SIZE)  # between inner faces
    long_x0 = stretcher1_x + LEG_SIZE

    # Place centered through leg thickness in Y
    front_long_y = (LEG_SIZE - LONG_STRETCH_X) / 2.0
    back_long_y  = back_leg_y + (LEG_SIZE - LONG_STRETCH_X) / 2.0

    long_front = build_long_stretcher(
      model, "Long Stretcher Front",
      Geom::Point3d.new(long_x0, front_long_y, LONG_STRETCH_H),
      span_x
    )
    long_back = build_long_stretcher(
      model, "Long Stretcher Back",
      Geom::Point3d.new(long_x0, back_long_y, LONG_STRETCH_H),
      span_x
    )

    # ----------------------------
    # Joinery cuts in slabs (holes + slots)
    # ----------------------------
    cut_joinery!(model, slab_a, slab_b, [stretcher1_x, stretcher2_x])

    model.commit_operation

    # Optional: Zoom to extents
    model.active_view.zoom_extents
  end
end

# Run it:
SplitTopMoravianWorkbench.build
