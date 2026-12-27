#[path = "../src/button.rs"]
mod button;
#[path = "../src/grains.rs"]
mod grains;
#[path = "../src/picture.rs"]
mod picture;
#[path = "../src/rain.rs"]
mod rain;
#[path = "../src/shade.rs"]
mod shade;
mod support;

mod math {
    use std::f64::consts::TAU;

    fn wave(turns: f64) -> f32 {
        let turn = turns - (turns + 0.5).floor();
        let arc = 8.0 * turn * (1.0 - 2.0 * turn.abs());
        (arc * (0.775 + 0.225 * arc.abs())) as f32
    }

    pub fn sin(x: f32) -> f32 {
        wave(f64::from(x) / TAU)
    }

    pub fn cos(x: f32) -> f32 {
        wave(f64::from(x) / TAU + 0.25)
    }
}

fn compare(kind: &str, answers: impl Iterator<Item = String>) {
    let recorded = include_str!("swift.txt").lines().filter(|line| line.starts_with(kind)).collect::<Vec<_>>();
    let answers = answers.collect::<Vec<_>>();
    let wrong = (0..answers.len()).filter(|index| recorded.get(*index) != Some(&answers[*index].as_str()));
    let wrong = wrong.collect::<Vec<_>>();
    assert!(recorded.len() == answers.len() && wrong.is_empty(), "{kind}: {wrong:?} of {}", recorded.len());
}

#[test]
fn the_rain_has_the_recorded_pixels_of_swift() {
    let mut random = support::Random(4493);
    compare("rain", (0..120).map(|_| support::rain(&mut random)));
}

#[test]
fn the_button_and_its_grains_have_the_recorded_pixels_of_swift() {
    let mut random = support::Random(4628);
    let answers = (0..400).map(|_| support::button(&mut random)).collect::<Vec<_>>();
    compare("track", answers.iter().map(|[track, _]| track.clone()));
    compare("grains", answers.iter().map(|[_, grains]| grains.clone()));
}
