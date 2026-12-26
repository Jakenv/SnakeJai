#run {
#if OS == .WINDOWS && !DEBUG { // Debug builds need the console for their logs.
        WR :: #import "Windows_Resources";
        WR.disable_runtime_console();
    }
}

GRID_WIDTH       :: 20;
MAX_SNAKE_LENGTH :: GRID_WIDTH * GRID_WIDTH;
SCORE_ROWS       :: 2;  // Height of the score strip above the board, in cells.
START_CELL_SIZE  :: 32; // In pixels. After that it follows the window size.

TICK_RATE     : float64 : 0.09;  // Seconds between moves at the start of a game.
TICK_SPEEDUP  : float64 : 0.001; // How much faster each food makes the snake.
MIN_TICK_RATE : float64 : 0.05;

BOSS_INTERVAL :: 10;
BOSS_HP :: 3;
BEAM_TICKS :: 3;
CORE_COLOR :: Vector4.{1, .83, .2, 1};

MAX_HP            :: 3;
INVULNERABLE_TIME :: 1.0; // Seconds without damage after a hit.

BOOST_PICKUPS :: 4;   // Every this many foods...
BUFF_TIME     :: 4.0; // All buffs last this many seconds.
Buff :: enum { NONE; SPEED; SLOW_TIME; NO_OBSTACLES; }
SLOW_FACTOR :: 0.6; // Movement speed during slow time.
BOOST_FACTOR  :: 0.6; // Length of a move while boosted, compared to normal.

START_OBSTACLES :: 3; // One more is added for every 2 points.
MAX_OBSTACLES   :: 15;

SHAKE_DECAY    :: 2.0; // How fast shaking stops. A full shake of 1 lasts 1/SHAKE_DECAY seconds.
SHAKE_DISTANCE :: 0.8; // In cells.
SHAKE_ANGLE    :: 0.06; // In radians.

HIGH_SCORE_FILE :: "highscore.txt"; // Stored next to the executable.
LOG_FILE        :: "logs.txt";      // Same. Only used by optimized builds, and overwritten on every start.

TEXT_SIZE      :: 0.85; // Font heights, in cells.
TITLE_SIZE     :: 2.0;
TEXT_COLOR     :: Vector4.{1, 1, 1, 1};
DIM_TEXT_COLOR :: Vector4.{.65, .6, .6, 1};
SELECTED_COLOR :: Vector4.{1, .8, .2, 1};
SNAKE_COLOR    :: Vector4.{.50, .50, .50, 1};
BOOST_COLOR    :: Vector4.{.95, .75, .30, 1};
HURT_COLOR     :: Vector4.{1, .25, .30, 1};
FOOD_COLOR     :: Vector4.{.1, .90, .90, 1};

Game_State :: enum { MENU; PLAYING; PAUSED; GAME_OVER; WON; }

Menu :: struct { title: string; items: [] string; }
MENUS :: Menu.[ // One for each Game_State, in the same order.
    .{"Snake",      .["Start", "Quit"]},
    .{"",           .[]},
    .{"Paused",     .["Resume", "Restart", "Main Menu"]},
    .{"Game Over!", .["Play Again", "Main Menu"]},
    .{"You won!",   .["Play Again", "Main Menu"]},
];

my_window: Window_Type;
cell_size:    float; // Board layout in pixels.
board_size:   float;
board_origin: Vector2;
view_center: Vector2; // How the board is currently shown, including shaking. See to_screen().
view_axis:   Vector2;

state: Game_State;
menu_selected: int;
score: int;
high_score: int;

snake: [MAX_SNAKE_LENGTH] Vector2;
snake_count: int;           // Number of segments, including head and tail.
previous_tail_pos: Vector2; // Where the tail was before the last move, for smooth drawing.
move_direction: Vector2;    // Direction of the last move made.
next_direction: Vector2;    // Direction requested by the player, applied on the next move.
food_pos: Vector2;
tick_timer: float64;        // Time left until the next move.
tick_duration: float64;     // Total length of the current move.

boss_hp: int; // Zero outside a fight.
beam_vertical: bool;
beam_lane: float;
beam_ticks: int; // Counts down through the warning, then the live beam.

hp: int;
invulnerable_timer: float;
buff: Buff;
buff_timer: float;
obstacles: [MAX_OBSTACLES] Vector2;
obstacle_count: int;

shake: float; // From 0 to 1.

log_file: File;

main :: () {
    #if OS == .WINDOWS {
        Windows :: #import "Windows";
        Windows.SetProcessDPIAware();
        Windows.timeBeginPeriod(1);
    }

    set_working_directory(path_strip_filename(get_path_of_running_executable()));
    random_seed(current_time_consensus().low);

    // Debug builds log to the terminal, optimized builds to a file. DEBUG comes from first.jai.
    // If the file can't be opened, we keep the default logger, which uses the terminal.
    #if DEBUG {
        context.logger = game_logger;
    } else {
        file, opened := file_open(LOG_FILE, for_writing = true);
        if opened { log_file = file; context.logger = game_logger; }
    }
    log("start: % build", ifx DEBUG then "debug" else "optimized");

    my_window = create_window(GRID_WIDTH * START_CELL_SIZE, (GRID_WIDTH + SCORE_ROWS) * START_CELL_SIZE, "Snake");
    Simp.set_render_target(my_window, .LEFT_HANDED);

    // On macOS, OpenGL's own vsync blocks for irregular amounts of time, which makes motion uneven. The system
    // composites windows, so they don't tear without it. We turn it off and match the display's refresh rate ourselves.
    // On other platforms the driver's vsync is normally on, and we only cap the frame rate in case it isn't.
    #if OS == .MACOS {
        swap_interval: s32 = 0;
        AppKit.NSOpenGLContext.setValues(AppKit.NSOpenGLContext.currentContext(), *swap_interval, .NSOpenGLContextParameterSwapInterval);
    }

    head_texture, body_texture, tail_texture, food_texture: Simp.Texture;
    texture_names    := string.["textures/head.png", "textures/body.png", "textures/tail.png", "textures/food.png"];
    texture_pointers := (*Simp.Texture).[*head_texture, *body_texture, *tail_texture, *food_texture];
    for name: texture_names {
        success := Simp.texture_load_from_file(texture_pointers[it_index], name);
        if !success  log_error("Unable to load texture '%'.\n", name);
        assert(success);
    }

    if file_exists(HIGH_SCORE_FILE) {
        text, success := read_entire_file(HIGH_SCORE_FILE);
        if success  high_score = string_to_int(text);
    }
    log("high score: loaded %", high_score);

    quit := false;
    logged_state := state;
    last_time := seconds_since_init();
    next_frame_time := last_time;

    while !quit {
        // Layout: fit the largest possible board, plus the score strip above it, into the window and center them.
        Input.update_window_events();
        for Input.get_window_resizes()  if it.window == my_window  Simp.update_window(my_window);

        {
            width, height := Simp.get_render_dimensions(my_window);

            // Whole-pixel cells, so there are no seams between segments.
            cell_pixels  := max(min(width / GRID_WIDTH, height / (GRID_WIDTH + SCORE_ROWS)), 1);
            board_pixels := cell_pixels * GRID_WIDTH;
            strip_pixels := cell_pixels * SCORE_ROWS;

            cell_size    = xx cell_pixels;
            board_size   = xx board_pixels;
            board_origin = .{xx ((width - board_pixels) / 2), xx ((height - board_pixels - strip_pixels) / 2 + strip_pixels)};
        }

        // Input
        for Input.events_this_frame {
            if it.type == .QUIT  quit = true;
            if it.type != .KEYBOARD || !it.key_pressed || it.repeat  continue;
            log("input: %", it.key_code);

            if state == .PLAYING {
                wanted: Vector2;
                if it.key_code == {
                    case .ARROW_UP;    wanted = .{0, -1};
                    case .ARROW_DOWN;  wanted = .{0, 1};
                    case .ARROW_LEFT;  wanted = .{-1, 0};
                    case .ARROW_RIGHT; wanted = .{1, 0};
                    case .ESCAPE; #through;
                    case .F1;          state = .PAUSED; menu_selected = 0;
                }

                // Compare with the last move made, so quick presses can't reverse the snake into itself.
                if wanted != .{0, 0} && wanted != -move_direction  next_direction = wanted;
                continue;
            }

            items := MENUS[cast(int) state].items;
            if it.key_code == {
                case .ARROW_UP;   menu_selected = (menu_selected + items.count - 1) % items.count;
                case .ARROW_DOWN; menu_selected = (menu_selected + 1) % items.count;
                case .ESCAPE; #through;
                case .F1;         if state == .PAUSED  state = .PLAYING;

                case .ENTER;
                    if items[menu_selected] == {
                        case "Resume";    state = .PLAYING;
                        case "Main Menu"; state = .MENU; menu_selected = 0;
                        case "Quit";      quit = true;

                        case; // Start, Restart and Play Again.
                            state = .PLAYING;
                            score = 0;
                            boss_hp = 0;
                            hp = MAX_HP;
                            invulnerable_timer = 0;
                            buff = .NONE;
                            buff_timer = 0;
                            shake = 0;
                            move_direction = .{0, 1};
                            next_direction = move_direction;
                            tick_duration  = TICK_RATE;
                            tick_timer     = TICK_RATE;

                            snake_count = 3;
                            snake[0] = .{GRID_WIDTH/3, GRID_WIDTH/3};
                            snake[1] = snake[0] - move_direction;
                            snake[2] = snake[1] - move_direction;
                            previous_tail_pos = snake[2] - move_direction;
                            place_food_and_obstacles();
                    }
            }
        }

        // Update: moves happen at a fixed rate that doesn't depend on the frame rate. Drawing fills in the motion between them.
        now := seconds_since_init();
        dt  := min(now - last_time, 0.1); // Limited, so a long stall doesn't cause a burst of moves.
        last_time = now;

        if state != .PAUSED  shake = max(shake - cast(float) dt * SHAKE_DECAY, 0);
        if state == .PLAYING {
            // Slow only the movement clock, so the buff still lasts four real seconds.
            tick_timer -= dt;
            if buff == .SLOW_TIME  tick_timer += min(dt, cast(float64) buff_timer) * (1 - SLOW_FACTOR);
            invulnerable_timer = max(invulnerable_timer - cast(float) dt, 0);
            if buff != .NONE {
                buff_timer = max(buff_timer - cast(float) dt, 0);
                if buff_timer == 0 {
                    log("buff: % ended", buff);
                    restore_obstacles := buff == .NO_OBSTACLES;
                    buff = .NONE;
                    if restore_obstacles  place_food_and_obstacles(keep_food = true);
                }
            }
        }

        while state == .PLAYING && tick_timer <= 0 {
            // Leftover time carries over to the next move, so the average speed is exact.
            tick_duration = max(TICK_RATE - score * TICK_SPEEDUP, MIN_TICK_RATE);
            if buff == .SPEED  tick_duration *= BOOST_FACTOR;
            tick_timer   += tick_duration;

            // Move every segment to where the one in front of it was, then move the head, wrapping around the edges.
            previous_tail_pos = snake[snake_count-1];
            for < 1..snake_count-1  snake[it] = snake[it-1];

            move_direction = next_direction;
            snake[0] += move_direction;
            unwrapped := snake[0];
            if snake[0].x < 0            snake[0].x += GRID_WIDTH;
            if snake[0].x >= GRID_WIDTH  snake[0].x -= GRID_WIDTH;
            if snake[0].y < 0            snake[0].y += GRID_WIDTH;
            if snake[0].y >= GRID_WIDTH  snake[0].y -= GRID_WIDTH;

            log("move: to %, %", snake[0].x, snake[0].y);

            if snake[0] != unwrapped { // Crossed an edge.
                shake = max(shake, .5);
                log("move: crossed an edge");
            }

            // Hitting something costs HP, but the snake goes through it. Obstacles break.
            // While boosted, smashing an obstacle gives HP back instead.
            hit := false;
            if boss_hp > 0 {
                // A shot stays locked on one lane. Scale the warning to roughly 0.7 seconds or more at the current speed.
                if beam_ticks <= BEAM_TICKS {
                    lane := ifx beam_vertical then snake[0].x else snake[0].y;
                    hit = lane == beam_lane;
                    if hit  log("boss: beam hit the head");
                }
                beam_ticks -= 1;
                if beam_ticks == BEAM_TICKS  shake = max(shake, .35);
                if beam_ticks == 0 {
                    beam_vertical = !beam_vertical;
                    beam_lane = ifx beam_vertical then snake[0].x else snake[0].y;
                    beam_ticks = BEAM_TICKS + max(14 - 2 * (BOSS_HP - boss_hp), cast(int) ceil(.7 / tick_duration));
                }
            }
            for 1..snake_count-1  if snake[it] == snake[0]  hit = true;
            for i: 0..obstacle_count-1 {
                if obstacles[i] != snake[0]  continue;
                obstacle_count -= 1;
                obstacles[i] = obstacles[obstacle_count];
                if buff == .SPEED {
                    hp = min(hp + 1, MAX_HP);
                    log("hp: %/%, smashed an obstacle while boosted", hp, MAX_HP);
                    shake = max(shake, .7);
                } else {
                    hit = true;
                }
                break;
            }

            if hit && invulnerable_timer > 0  log("hp: %/%, hit ignored while invulnerable", hp, MAX_HP);
            if hit && invulnerable_timer <= 0 {
                hp -= 1;
                log("hp: %/%, hit something", hp, MAX_HP);
                invulnerable_timer = INVULNERABLE_TIME;
                shake = 1;
                if hp == 0 { state = .GAME_OVER; menu_selected = 0; }
            }

            if state == .PLAYING && snake[0] == food_pos {
                snake[snake_count] = previous_tail_pos;
                snake_count += 1;
                score += 1;
                shake = max(shake, .4);
                log("pickup: food at %, %, score %, length %", food_pos.x, food_pos.y, score, snake_count);

                // Every fourth pickup guarantees speed. Other pickups can grant a random buff.
                old_buff := buff;
                if score % BOOST_PICKUPS == 0 {
                    buff = .SPEED;
                    shake = max(shake, .7);
                } else if buff == .NONE {
                    if random_get() % 6 == {
                        case 0; buff = .SLOW_TIME;
                        case 1; buff = .NO_OBSTACLES;
                    }
                }
                if buff != old_buff || score % BOOST_PICKUPS == 0 {
                    buff_timer = BUFF_TIME;
                    log("buff: % -> % for % seconds", old_buff, buff, BUFF_TIME);
                }

                if score > high_score {
                    high_score = score;
                    success := write_entire_file(HIGH_SCORE_FILE, tprint("%", high_score));
                    if success  log("high score: saved %", high_score);
                    else        log_error("Unable to save the high score.");
                }

                if boss_hp > 0 {
                    boss_hp -= 1;
                    shake = max(shake, .75);
                    log("boss: core eaten, % hp left", boss_hp);
                    if boss_hp == 0 {
                        hp = min(MAX_HP, hp + 1);
                        invulnerable_timer = INVULNERABLE_TIME;
                        log("boss: defeated, hp %/%", hp, MAX_HP);
                    }
                } else if score % BOSS_INTERVAL == 0 && snake_count + BOSS_HP <= MAX_SNAKE_LENGTH {
                    boss_hp = BOSS_HP;
                    beam_vertical = move_direction.y != 0;
                    beam_lane = ifx beam_vertical then snake[0].x else snake[0].y;
                    beam_ticks = BEAM_TICKS + 24;
                    shake = .8;
                    log("boss: Viper arrived at score %", score);
                }

                if snake_count == MAX_SNAKE_LENGTH { state = .WON; menu_selected = 0; }
                else                               place_food_and_obstacles();
            }
        }

        if state != logged_state {
            log("state: % -> %", logged_state, state);
            logged_state = state;
        }

        // Draw
        board_end := board_origin + Vector2.{board_size, board_size};

        // Shaking gets weaker quickly, and uses sines so it looks the same at any frame rate.
        {
            strength := shake * shake;
            t := cast(float) (now - floor(now / 1000) * 1000);

            angle := SHAKE_ANGLE * strength * sin(t * 71);

            view_center = board_origin + Vector2.{board_size, board_size} * .5;
            view_center += Vector2.{sin(t * 83), sin(t * 97 + 2)} * (strength * SHAKE_DISTANCE * cell_size);

            view_axis = Vector2.{cos(angle), sin(angle)} * cell_size;
        }

        // Darker margins, so the board edges are visible when the window isn't square. The board glows red after a hit.
        Simp.clear_render_target(.08, .04, .04, 1);
        Simp.set_shader_for_color();
        hurt := invulnerable_timer / INVULNERABLE_TIME;
        Simp.immediate_quad(to_screen(.{0, 0}), to_screen(.{GRID_WIDTH, 0}), to_screen(.{GRID_WIDTH, GRID_WIDTH}), to_screen(.{0, GRID_WIDTH}), .{.15 + .3 * hurt, .08, .08, 1});

        if state != .MENU {
            // How far we are into the current move, from 0 to 1.
            progress := cast(float) clamp(1 - tick_timer / tick_duration, 0, 1);
            if state == .WON  progress = 1;

            snake_color := SNAKE_COLOR;
            if buff == .SPEED         snake_color = BOOST_COLOR;
            if invulnerable_timer > 0  snake_color = HURT_COLOR;

            for 0..obstacle_count-1 {
                draw_sprite(null, obstacles[it], .{1, 0}, color = .{.45, .20, .15, 1});
                draw_sprite(null, obstacles[it], .{1, 0}, .3, .7, .{.75, .40, .20, 1});
            }

            if boss_hp > 0 {
                // Viper fires from the left or top edge. Amber dashes warn, solid red deals damage.
                axis := ifx beam_vertical then Vector2.{0, 1} else Vector2.{1, 0};
                across := Vector2.{axis.y, axis.x};
                muzzle := across * beam_lane;
                live := beam_ticks <= BEAM_TICKS;
                for 0..GRID_WIDTH-1 {
                    cell := muzzle + axis * cast(float) it;
                    if live {
                        draw_sprite(null, cell, axis, color = .{.8, .06, .12, 1});
                        draw_sprite(null, cell, across, .41, .59, .{1, .8, .65, 1});
                    } else {
                        draw_sprite(null, cell, axis, color = .{.32, .14, .08, 1});
                        draw_sprite(null, cell, across, .45, .55, CORE_COLOR);
                        draw_sprite(null, cell, axis, .8, 1, .{.32, .14, .08, 1});
                    }
                }
                // Red mask with paired eyes and fangs, facing along the beam.
                origin := muzzle + Vector2.{.5, .5};
                for side: float.[-1, 1] {
                    for part: 0..2 {
                        offset := ifx part == 0 then .22 else .29;
                        center := origin + across * (offset * side);
                        along := axis * .47;
                        wide := across * .24;
                        color := Vector4.{.84, .09, .18, 1};
                        if part == 1 { center -= axis * .1; along = axis * .1; wide = across * .09; color = CORE_COLOR; }
                        if part == 2 { center += axis * .48; along = axis * .18; wide = across * .065; color = TEXT_COLOR; }
                        Simp.immediate_quad(to_screen(center - along - wide), to_screen(center + along - wide),
                                            to_screen(center + along + wide), to_screen(center - along + wide), color);
                    }
                }
            }

            // The head slides out of snake[1] into snake[0], and the tail slides into its last cell.
            // Everything in between stays still, so the snake also looks right in corners.
            last := snake_count - 1;
            for 2..last-1  draw_sprite(*body_texture, snake[it], .{1, 0}, color = snake_color);
            draw_sprite(*body_texture, snake[1], move_direction, 0, progress, snake_color); // The part the head has already left.

            // The tail stays where it is when the snake has just grown.
            tail_moved := previous_tail_pos != snake[last];
            tail_direction := ifx tail_moved then snake[last] - previous_tail_pos else snake[last-1] - snake[last];
            if tail_direction.x >  1  tail_direction.x -= GRID_WIDTH; // These two cells are on opposite edges.
            if tail_direction.x < -1  tail_direction.x += GRID_WIDTH;
            if tail_direction.y >  1  tail_direction.y -= GRID_WIDTH;
            if tail_direction.y < -1  tail_direction.y += GRID_WIDTH;

            if tail_moved {
                draw_sprite(*body_texture, snake[last], tail_direction, progress, 1, snake_color); // The part the tail hasn't reached yet.
                draw_sprite(*tail_texture, snake[last], tail_direction, progress - 1, progress, snake_color);
            } else {
                draw_sprite(*tail_texture, snake[last], tail_direction, color = snake_color);
            }

            draw_sprite(*head_texture, snake[0], move_direction, progress - 1, progress, snake_color);
            if boss_hp > 0 {
                center := food_pos + Vector2.{.5, .5};
                Simp.set_shader_for_color();
                for 0..2 {
                    radius := ifx it == 0 then .69 else ifx it == 1 then .49 else .23;
                    dx := Vector2.{radius, 0};
                    dy := Vector2.{0, radius};
                    color := ifx it == 1 then Vector4.{.43, .14, .03, 1} else CORE_COLOR;
                    Simp.immediate_quad(to_screen(center - dy), to_screen(center + dx), to_screen(center + dy), to_screen(center - dx), color);
                }
            } else if state != .WON  draw_sprite(*food_texture, food_pos, .{1, 0}, color = FOOD_COLOR);
        }

        // Score strip
        strip_y := board_origin.y - cell_size * SCORE_ROWS / 2;
        show_buff := buff != .NONE && (state == .PLAYING || state == .PAUSED);
        show_boss := boss_hp > 0 && state != .MENU;
        if show_buff || show_boss  strip_y -= cell_size * .4;
        draw_text(tprint("Score: %", score),     board_origin.x + cell_size / 2, strip_y, 0, TEXT_SIZE, TEXT_COLOR);
        draw_text(tprint("Best: %", high_score), board_end.x - cell_size / 2,    strip_y, 1, TEXT_SIZE, DIM_TEXT_COLOR);

        if state != .MENU {
            // HP bar, in the middle of the strip
            bar_size := Vector2.{cell_size * 4, cell_size * .6};
            bar      := Vector2.{(board_origin.x + board_end.x - bar_size.x) / 2, strip_y - bar_size.y / 2};
            gap      := max(cell_size * .1, 1);
            draw_text("HP", bar.x - cell_size * .4, strip_y, 1, TEXT_SIZE, TEXT_COLOR);

            Simp.set_shader_for_color();
            for 0..MAX_HP-1 {
                x0 := bar.x + bar_size.x * it / MAX_HP;
                x1 := bar.x + bar_size.x * (it + 1) / MAX_HP - gap;
                Simp.immediate_quad(x0, bar.y, x1, bar.y + bar_size.y, ifx it < hp then Vector4.{.85, .20, .25, 1} else .{.25, .12, .12, 1});
            }

            if show_boss {
                draw_text(tprint("VIPER  %/%  Eat gold", boss_hp, BOSS_HP), board_origin.x + cell_size * .5, board_origin.y - cell_size * .55, 0, .63, CORE_COLOR);
            }
            if show_buff {
                label := "Speed";
                color := BOOST_COLOR;
                if buff == .SLOW_TIME    { label = "Slow Time";    color = Vector4.{.4, .8, 1, 1}; }
                if buff == .NO_OBSTACLES { label = "No Obstacles"; color = Vector4.{.4, 1, .6, 1}; }
                Simp.immediate_quad(board_origin.x, board_origin.y - cell_size * .15, board_origin.x + board_size * buff_timer / BUFF_TIME, board_origin.y, color);
                label_x := ifx show_boss then board_end.x - cell_size * .5 else board_origin.x + board_size / 2;
                draw_text(label, label_x, board_origin.y - cell_size * .55, ifx show_boss then 1.0 else .5, .65, color);
            }
        }

        if state != .PLAYING {
            // Dim the board, so the text is readable on top of the snake.
            Simp.set_shader_for_color(enable_blend = true);
            Simp.immediate_quad(board_origin.x, board_origin.y, board_end.x, board_end.y, .{0, 0, 0, .6});

            // Center the whole menu, title included, on the board.
            menu := MENUS[cast(int) state];
            title_height := cell_size * 3;
            item_height  := cell_size * 1.5;
            x := board_origin.x + board_size / 2;
            y := board_origin.y + (board_size - title_height - item_height * menu.items.count) / 2;

            draw_text(menu.title, x, y + title_height / 2, .5, TITLE_SIZE, TEXT_COLOR);
            y += title_height;

            for menu.items {
                color := ifx it_index == menu_selected then SELECTED_COLOR else DIM_TEXT_COLOR;
                draw_text(it, x, y + item_height / 2, .5, TEXT_SIZE, color);
                y += item_height;
            }
        }

        Simp.swap_buffers(my_window);
        reset_temporary_storage();

        //
        // Wait for the next frame
        //
        target_fps: float64 = 240;
        #if OS == .MACOS {
            // The window can move between displays, so look this up every frame.
            get_object :: #type (*void, ObjC.Selector) -> *void #c_call;
            get_int    :: #type (*void, ObjC.Selector) -> s64 #c_call;

            target_fps = 60;
            screen := (cast(get_object) ObjC.objc_msgSend)(my_window, ObjC.selector("screen"));
            if screen { // Null when the window is off screen.
                fps := (cast(get_int) ObjC.objc_msgSend)(screen, ObjC.selector("maximumFramesPerSecond")); // Needs macOS 12.
                if fps > 0  target_fps = xx fps;
            }
        }
        next_frame_time = max(next_frame_time + 1 / target_fps, seconds_since_init()); // Don't try to catch up after a slow frame.

        // Sleeping isn't precise, so stop a little early and spin for the rest.
        SPIN_TIME :: 0.002;
        while next_frame_time - seconds_since_init() > SPIN_TIME  sleep_milliseconds(1);
        while seconds_since_init() < next_frame_time {}
    }

    log("quit: score %, high score %", score, high_score);
}

// Adds the time to each message. This also receives messages from modules, like Simp.
game_logger :: (message: string, data: *void, info: Log_Info) {
    kind := ifx info.common_flags & .ERROR then "ERROR " else "";
    line := tprint("[%] %%", formatFloat(seconds_since_init(), width = 9, trailing_width = 3, zero_removal = .NO), kind, trim_right(message));

    #if DEBUG {
        print("%\n", line, to_standard_error = kind != "");
    } else {
        file_write(*log_file, tprint("%\n", line));
        #if OS != .WINDOWS  file_flush(log_file); // So nothing is lost in a crash. On Windows, file_write isn't buffered.
    }
}

// Moves the food to a random free cell, and replaces all obstacles. Expects that there is a free cell.
place_food_and_obstacles :: (keep_food := false) {
    while !keep_food {
        food_pos = .{xx (random_get() % GRID_WIDTH), xx (random_get() % GRID_WIDTH)};

        on_snake := false;
        for 0..snake_count-1  if snake[it] == food_pos  on_snake = true;
        if !on_snake  break;
    }

    obstacle_count = 0;
    wanted := min(START_OBSTACLES + score / 2, MAX_OBSTACLES);
    if boss_hp > 0 || buff == .NO_OBSTACLES  wanted = 0;
    for 1..wanted * 10 { // Limited tries, because the board can be nearly full.
        if obstacle_count == wanted  break;
        pos := Vector2.{xx (random_get() % GRID_WIDTH), xx (random_get() % GRID_WIDTH)};

        // Keep some distance from the head, also across the edges, so there's time to react.
        dx := abs(pos.x - snake[0].x);
        dy := abs(pos.y - snake[0].y);
        taken := pos == food_pos || min(dx, GRID_WIDTH - dx) + min(dy, GRID_WIDTH - dy) < 6;
        for i: 0..snake_count-1     if snake[i] == pos      taken = true;
        for i: 0..obstacle_count-1  if obstacles[i] == pos  taken = true;
        if taken  continue;

        obstacles[obstacle_count] = pos;
        obstacle_count += 1;
    }

    log("spawn: food at %, %, % obstacles", food_pos.x, food_pos.y, obstacle_count);
}

// Converts a position on the board, in cells, to pixels.
to_screen :: (position: Vector2) -> Vector2 {
    p := position - Vector2.{GRID_WIDTH, GRID_WIDTH} * .5;
    return view_center + Vector2.{p.x * view_axis.x - p.y * view_axis.y, p.x * view_axis.y + p.y * view_axis.x};
}

// Draws a sprite in a cell, rotated to face direction. It covers the cell between from and to, measured along direction:
// 0 to 1 is the whole cell, and -0.5 to 0.5 is a sprite that is halfway into the cell. Without a texture it's a plain color.
draw_sprite :: (texture: *Simp.Texture, cell: Vector2, direction: Vector2, from := 0.0, to := 1.0, color := SNAKE_COLOR) {
    if texture  Simp.set_shader_for_images(texture);
    else        Simp.set_shader_for_color();

    // Facing left is a 180 degree rotation, which would turn the head upside down, so mirror the texture.
    top, bottom := 0.0, 1.0;
    if direction.x < 0  top, bottom = 1.0, 0.0;

    // A sprite entering through an edge is cut in two: the second part is still on the opposite side of the board.
    previous := cell - direction;
    is_cut   := from < 0 && (previous.x < 0 || previous.y < 0 || previous.x >= GRID_WIDTH || previous.y >= GRID_WIDTH);

    for 0..ifx is_cut then 1 else 0 {
        center := cell + Vector2.{.5, .5};
        start, end := from, to;
        u0, u1 := 0.0, 1.0; // The part of the texture that's used, measured along direction.
        if is_cut {
            split := -from / (to - from);
            if it == 0 { start = 0; u0 = split; }
            else       { start = from + 1; end = 1; u1 = split; center = previous + direction * GRID_WIDTH + Vector2.{.5, .5}; }
        }

        back  := center + direction * (start - .5);
        front := center + direction * (end   - .5);
        side  := Vector2.{-direction.y, direction.x} * .5;
        Simp.immediate_quad(to_screen(back - side), to_screen(front - side), to_screen(front + side), to_screen(back + side), color,
                            .{u0, top}, .{u1, top}, .{u1, bottom}, .{u0, bottom});
    }
}

// Draws text centered vertically on center_y. For align, 0 puts the left edge at x, 0.5 the center, and 1 the right edge.
draw_text :: (text: string, x: float, center_y: float, align: float, size_in_cells: float, color: Vector4) {
    // Simp caches fonts by size, so this only loads when the size changes.
    font := Simp.get_font_at_size("font", "font.ttf", max(cast(int) (cell_size * size_in_cells), 1));
    assert(font != null);

    left := x - Simp.prepare_text(font, text) * align;
    baseline := center_y + font.typical_ascender / 2.0; // Simp positions text by the bottom of its capital letters.
    Simp.draw_prepared_text(font, cast(int) left, cast(int) baseline, color);
}


#import "Window_Creation";
#import "Basic";
#import "Math";
#import "System";
#import "String";
#import "Random";
#import "File";
#import "File_Utilities";

Simp  :: #import "Simp";
Input :: #import "Input";

#if OS == .MACOS {
    ObjC   :: #import "Objective_C";
    AppKit :: #import "Objective_C/AppKit";
}
