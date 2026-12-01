use chrono::{DateTime, NaiveDateTime, NaiveTime, TimeZone, Utc};
use std::io;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, Instant};

#[derive(Clone, serde::Deserialize)]
pub(crate) struct Schedule {
    #[serde(deserialize_with = "parse_start_time")]
    day_start: NaiveTime,
    #[serde(deserialize_with = "parse_start_time")]
    night_start: NaiveTime,
    day_percent: u8,
    night_percent: u8,
}

fn parse_start_time<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<NaiveTime, D::Error> {
    let time = <String as serde::Deserialize>::deserialize(deserializer)?;
    NaiveTime::parse_from_str(&time, "%H:%M")
        .map_err(|_| serde::de::Error::custom("expected a 24-hour time in HH:MM format"))
}

impl Schedule {
    pub(crate) fn validate(&self) -> Result<(), String> {
        if self.day_start == self.night_start {
            return Err("Brightness day_start and night_start must differ".into());
        }
        if !(1..=100).contains(&self.night_percent)
            || !(self.night_percent..=100).contains(&self.day_percent)
        {
            return Err("Brightness levels must be 1–100, with night at or below day".into());
        }
        Ok(())
    }

    fn period_at<Tz: TimeZone>(&self, now: &DateTime<Tz>) -> Option<(DateTime<Utc>, u8)> {
        let timezone = now.timezone();
        let today = now.date_naive();
        let now = now.to_utc();
        [Some(today), today.pred_opt()]
            .into_iter()
            .flatten()
            .flat_map(|date| {
                [
                    (date.and_time(self.day_start), self.day_percent),
                    (date.and_time(self.night_start), self.night_percent),
                ]
            })
            .filter_map(|(start, percent)| {
                let instant = boundary_instant(&timezone, start)?;
                (instant <= now).then_some((instant, start, percent))
            })
            .max_by_key(|&(instant, start, _)| (instant, start))
            .map(|(instant, _, percent)| (instant, percent))
    }
}

// Use the first occurrence in a repeated hour. For a skipped time,
// advance to the first valid minute after the clock jumps forward.
fn boundary_instant<Tz: TimeZone>(
    timezone: &Tz,
    mut start: NaiveDateTime,
) -> Option<DateTime<Utc>> {
    for _ in 0..=24 * 60 {
        let candidates = match timezone.from_local_datetime(&start) {
            chrono::LocalResult::Single(instant) => [Some(instant), None],
            chrono::LocalResult::Ambiguous(first, second) => [Some(first), Some(second)],
            chrono::LocalResult::None => [None, None],
        };
        // Confirm each offset against the UTC timeline at the transition edges.
        if let Some(instant) = candidates
            .into_iter()
            .flatten()
            .map(|instant| instant.to_utc())
            .filter(|instant| instant.with_timezone(timezone).naive_local() == start)
            .min()
        {
            return Some(instant);
        }
        start = start.checked_add_signed(chrono::TimeDelta::minutes(1))?;
    }
    None
}

pub(crate) struct Controller {
    schedule: Option<Schedule>,
    device: PathBuf,
    applied_period: Option<DateTime<Utc>>,
    retry_at: Instant,
}

impl Controller {
    pub(crate) fn new(device: &str, schedule: Option<Schedule>) -> Result<Self, String> {
        if !matches!(
            Path::new(device).components().next(),
            Some(Component::Normal(name)) if name == device
        ) {
            return Err("Brightness device must be a name from /sys/class/backlight".into());
        }
        Ok(Self {
            device: Path::new("/sys/class/backlight").join(device),
            schedule,
            applied_period: None,
            retry_at: Instant::now(),
        })
    }

    pub(crate) fn update(&mut self, now: &DateTime<impl TimeZone>) {
        let Some((period, percent)) = self
            .schedule
            .as_ref()
            .and_then(|schedule| schedule.period_at(now))
        else {
            return;
        };
        if self.applied_period == Some(period) || Instant::now() < self.retry_at {
            return;
        }
        match self.set_scheduled_level(percent) {
            Ok(()) => self.applied_period = Some(period),
            Err(error) => {
                self.applied_period = None;
                eprintln!("Could not set backlight {}: {error}", self.device.display());
                self.retry_at = Instant::now() + Duration::from_secs(60);
            }
        }
    }

    pub(crate) fn adjust(&mut self, now: &DateTime<impl TimeZone>, increase: bool) {
        self.update(now);
        let result = (|| {
            let maximum = self.maximum()?;
            let current = self.read_level("brightness")?;
            let next = if increase {
                current.saturating_add(1)
            } else {
                current.saturating_sub(1)
            }
            .clamp(1, maximum);
            self.write_level(next)
        })();
        match result {
            Ok(()) => {
                self.applied_period = self
                    .schedule
                    .as_ref()
                    .and_then(|schedule| schedule.period_at(now))
                    .map(|(period, _)| period)
            }
            Err(error) => {
                eprintln!(
                    "Could not adjust backlight {}: {error}",
                    self.device.display()
                );
            }
        }
    }

    fn read_level(&self, attribute: &str) -> io::Result<u32> {
        std::fs::read_to_string(self.device.join(attribute))?
            .trim()
            .parse()
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))
    }

    fn maximum(&self) -> io::Result<u32> {
        let maximum = self.read_level("max_brightness")?;
        if maximum == 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "zero max_brightness",
            ));
        }
        Ok(maximum)
    }

    fn set_scheduled_level(&self, percent: u8) -> io::Result<()> {
        let maximum = self.maximum()?;
        let level = ((u64::from(maximum) * u64::from(percent) + 50) / 100).max(1) as u32;
        self.write_level(level)
    }

    fn write_level(&self, level: u32) -> io::Result<()> {
        std::fs::write(self.device.join("brightness"), level.to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn schedule_switches_at_boundaries_and_wraps_at_midnight() {
        let mut schedule: Schedule = toml::from_str(
            r#"
            day_start = "07:00"
            night_start = "22:00"
            day_percent = 50
            night_percent = 15
            "#,
        )
        .unwrap();
        schedule.validate().unwrap();
        let date = chrono::NaiveDate::from_ymd_opt(2026, 11, 22).unwrap();
        for (time, expected) in [
            ("00:00:00", 15),
            ("06:59:59", 15),
            ("07:00:00", 50),
            ("21:59:59", 50),
            ("22:00:00", 15),
        ] {
            assert_eq!(
                schedule
                    .period_at(&date.and_time(time.parse().unwrap()).and_utc())
                    .unwrap()
                    .1,
                expected
            );
        }
        let before_midnight = date.and_hms_opt(23, 59, 59).unwrap();
        let after_midnight = date.succ_opt().unwrap().and_hms_opt(0, 0, 0).unwrap();
        assert_eq!(
            schedule.period_at(&before_midnight.and_utc()),
            schedule.period_at(&after_midnight.and_utc())
        );
        std::mem::swap(&mut schedule.day_start, &mut schedule.night_start);
        for (time, expected) in [("00:00:00", 50), ("07:00:00", 15), ("22:00:00", 50)] {
            assert_eq!(
                schedule
                    .period_at(&date.and_time(time.parse().unwrap()).and_utc())
                    .unwrap()
                    .1,
                expected
            );
        }
    }

    #[test]
    fn daylight_saving_boundaries_fire_once_at_the_resolved_instant() {
        let mut schedule = Schedule {
            day_start: "01:30:00".parse().unwrap(),
            night_start: "22:00:00".parse().unwrap(),
            day_percent: 50,
            night_percent: 15,
        };
        let chicago = chrono_tz::America::Chicago;
        let period_at = |schedule: &Schedule, utc: &str| {
            let now = utc
                .parse::<DateTime<Utc>>()
                .unwrap()
                .with_timezone(&chicago);
            schedule.period_at(&now).unwrap()
        };

        assert_eq!(period_at(&schedule, "2026-11-01T06:29:59Z").1, 15);
        let first = period_at(&schedule, "2026-11-01T06:30:00Z");
        assert_eq!(first.1, 50);
        assert_eq!(period_at(&schedule, "2026-11-01T07:00:00Z"), first);
        assert_eq!(period_at(&schedule, "2026-11-01T07:30:00Z"), first);

        schedule.day_start = "02:30:00".parse().unwrap();
        assert_eq!(period_at(&schedule, "2026-03-08T07:59:59Z").1, 15);
        assert_eq!(period_at(&schedule, "2026-03-08T08:00:00Z").1, 50);
    }

    #[test]
    fn touch_steps_are_clamped_and_expire_at_the_next_transition() {
        let device =
            std::env::temp_dir().join(format!("raspiclock-backlight-{}", std::process::id()));
        std::fs::create_dir(&device).unwrap();
        std::fs::write(device.join("max_brightness"), "3").unwrap();
        let mut controller = Controller::new(
            "test",
            Some(Schedule {
                day_start: "07:00:00".parse().unwrap(),
                night_start: "22:00:00".parse().unwrap(),
                day_percent: 50,
                night_percent: 50,
            }),
        )
        .unwrap();
        controller.device = device.clone();
        let night = "2026-11-22T22:00:00Z".parse::<DateTime<Utc>>().unwrap();
        let midnight = "2026-11-23T00:00:00Z".parse::<DateTime<Utc>>().unwrap();
        let morning = "2026-11-23T07:00:00Z".parse::<DateTime<Utc>>().unwrap();

        controller.adjust(&night, false);
        assert_eq!(controller.read_level("brightness").unwrap(), 1);
        controller.adjust(&night, false);
        controller.update(&midnight);
        assert_eq!(controller.read_level("brightness").unwrap(), 1);
        controller.update(&morning);
        assert_eq!(controller.read_level("brightness").unwrap(), 2);
        controller.adjust(&morning, true);
        assert_eq!(controller.read_level("brightness").unwrap(), 3);
        controller.adjust(&morning, true);
        assert_eq!(controller.read_level("brightness").unwrap(), 3);

        let mut manual = Controller::new("test", None).unwrap();
        manual.device = device.clone();
        manual.update(&night);
        assert_eq!(manual.read_level("brightness").unwrap(), 3);
        manual.adjust(&night, false);
        manual.update(&morning);
        assert_eq!(manual.read_level("brightness").unwrap(), 2);
        manual.adjust(&morning, true);
        assert_eq!(manual.read_level("brightness").unwrap(), 3);

        std::fs::remove_dir_all(device).unwrap();
    }
}
