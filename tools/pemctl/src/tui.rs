use crate::{Cli, Data, Error, Report, Result, read_report};
use crossterm::event::{self, Event, KeyCode, KeyEventKind, KeyModifiers};
use ratatui::{
    Frame,
    layout::{Constraint, Layout},
    style::{Color, Style, Stylize},
    widgets::{Block, List, ListState, Paragraph, Wrap},
};

#[derive(Clone, Copy, PartialEq)]
enum Tab {
    Snapshot,
    Pins,
    Events,
    Alignment,
}

pub fn show(cli: &Cli, report: &mut Report) -> Result<()> {
    let mut terminal = ratatui::try_init().map_err(Error::io)?;
    let result = (|| -> Result<()> {
        let mut tab = Tab::Snapshot;
        let mut selected: usize = 0;
        if let Data::Comparison(c) = &report.data
            && let Some(d) = &c.first_difference
        {
            tab = Tab::Alignment;
            selected = d.row;
        }
        loop {
            terminal
                .draw(|frame| draw(frame, report, tab, selected))
                .map_err(Error::io)?;
            let Event::Key(key) = event::read().map_err(Error::io)? else {
                continue;
            };
            if key.kind == KeyEventKind::Release {
                continue;
            }
            let count = match &report.data {
                Data::Transfer(c, _) if tab == Tab::Pins => c.edges.len(),
                Data::Transfer(c, _) if tab == Tab::Events => c.bus_events.len(),
                Data::Comparison(c) if tab == Tab::Alignment => c.rows.len(),
                _ => report.lines().len(),
            };
            match key.code {
                KeyCode::Char('q') | KeyCode::Esc => break,
                KeyCode::Char('c') if key.modifiers.contains(KeyModifiers::CONTROL) => break,
                KeyCode::Tab if matches!(report.data, Data::Transfer(..)) => {
                    tab = match tab {
                        Tab::Snapshot => Tab::Pins,
                        Tab::Pins => Tab::Events,
                        Tab::Events | Tab::Alignment => Tab::Snapshot,
                    };
                    selected = 0;
                }
                KeyCode::Tab if matches!(report.data, Data::Comparison(_)) => {
                    if let Data::Comparison(c) = &report.data {
                        tab = if tab == Tab::Snapshot {
                            Tab::Alignment
                        } else {
                            Tab::Snapshot
                        };
                        selected = if tab == Tab::Alignment {
                            c.first_difference.as_ref().map_or(0, |d| d.row)
                        } else {
                            0
                        };
                    }
                }
                KeyCode::Down | KeyCode::Char('j') => {
                    selected = (selected + 1).min(count.saturating_sub(1))
                }
                KeyCode::Up | KeyCode::Char('k') => selected = selected.saturating_sub(1),
                KeyCode::Home => selected = 0,
                KeyCode::End => selected = count.saturating_sub(1),
                KeyCode::Char('r') if report.command == "status" || report.command == "devices" => {
                    *report = read_report(cli)?;
                    selected = 0;
                }
                _ => {}
            }
        }
        Ok(())
    })();
    let restore = ratatui::try_restore().map_err(Error::io);
    result.and(restore)
}
fn draw(frame: &mut Frame, report: &Report, tab: Tab, selected: usize) {
    let [header, body, footer] = Layout::vertical([
        Constraint::Length(2),
        Constraint::Min(2),
        Constraint::Length(2),
    ])
    .areas(frame.area());
    let title = match tab {
        Tab::Snapshot => "Telemetry",
        Tab::Pins => "Pin transitions",
        Tab::Events => "Bus events",
        Tab::Alignment => "Aligned edges and FIFO",
    };
    let color = if report.ok() {
        Color::LightCyan
    } else {
        Color::LightRed
    };
    frame.render_widget(
        Paragraph::new(format!(" pemctl   /   {}   /   {title}", report.command))
            .fg(color)
            .bold(),
        header,
    );
    let hint;
    let mut state = ListState::default().with_selected(Some(selected));
    if let Data::Transfer(c, _) = &report.data {
        hint = "Tab telemetry / pins / events   ↑↓ scroll   Home/End jump   q quit";
        if tab == Tab::Pins {
            let rows = c.edges.iter().map(|(tick, p)| {
                format!(
                    "{tick:>12}      {}     {}     {}     {}",
                    p >> 3,
                    (p >> 2) & 1,
                    (p >> 1) & 1,
                    p & 1
                )
            });
            let list = List::new(rows)
                .block(Block::bordered().title(format!(
                    " {} ticks     CS#   SCK  MOSI  MISO ",
                    c.status.clock_domain
                )))
                .highlight_style(Style::default().fg(Color::Black).bg(color));
            frame.render_stateful_widget(list, body, &mut state);
        } else if tab == Tab::Events {
            let rows = c.bus_events.iter().map(|e| {
                format!(
                    "{:>12}     {}     {}       0x{:02X}      {}      {}",
                    e.tick,
                    e.tx_words,
                    e.rx_words,
                    e.irq_flags,
                    u8::from(e.irq),
                    u8::from(e.dreq)
                )
            });
            let list = List::new(rows)
                .block(
                    Block::bordered().title(" Tick          TX    RX    IRQ flags   IRQ   DREQ "),
                )
                .highlight_style(Style::default().fg(Color::Black).bg(color));
            frame.render_stateful_widget(list, body, &mut state);
        }
    } else if let Data::Comparison(c) = &report.data {
        hint = "Tab summary / aligned edges   ↑↓ scroll   q quit";
        if tab == Tab::Alignment {
            let title = c
                .first_difference
                .as_ref()
                .map_or("Aligned capture".into(), |d| {
                    format!("First difference · {} · row {}", d.location(), d.row)
                });
            let list = List::new(c.rows.iter().map(String::as_str))
                .block(
                    Block::bordered()
                        .title(title)
                        .title_bottom(" Reference | Observed · tick (elapsed ns) MOSI/MISO "),
                )
                .highlight_symbol("› ")
                .highlight_style(Style::default().fg(Color::Black).bg(color));
            frame.render_stateful_widget(list, body, &mut state);
        }
    } else {
        hint = "r refresh   ↑↓ scroll   q quit";
    }
    if tab == Tab::Snapshot {
        let list = List::new(report.lines())
            .block(Block::bordered().title(" Snapshot "))
            .highlight_style(Style::default().fg(color).bold());
        frame.render_stateful_widget(list, body, &mut state);
    }
    frame.render_widget(Paragraph::new(hint).wrap(Wrap { trim: true }), footer);
}
