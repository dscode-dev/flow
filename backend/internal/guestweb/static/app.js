"use strict";
// Página do convite. A credencial fica no fragmento (#) e só sai no cabeçalho
// Invite-Token. Todo texto recebido entra como texto, nunca como HTML.
{
  const root = document.documentElement, body = document.body, app = document.getElementById("app");
  const ANSWERS = [["GOING", "Vou"], ["MAYBE", "Talvez"], ["DECLINED", "Não vou"]];
  let token = "", invite = null, picks = new Map(), renamed = new Map(), extras = [], serial = 0;
  let attempt = null, sending = false, justSent = false, message = "", invalid = "", loadedAt = 0;

  function h(tag, props, ...children) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) {
      if (v === false || v == null) continue;
      if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
      else if (k in el && typeof v === "boolean") el[k] = v;
      else el.setAttribute(k, v);
    }
    el.append(...children.flat(9).filter((c) => c != null && c !== false));
    return el;
  }
  const plural = (n, one, many) => n + " " + (n === 1 ? one : many);
  const slot = (guest, moment) => guest + "|" + moment;

  /* Datas: sempre no fuso do evento, que é onde as pessoas vão estar. */
  const fmt = (iso, zone, options) => new Intl.DateTimeFormat("pt-BR", { timeZone: zone || undefined, ...options }).format(new Date(iso));
  function when(m) {
    if (!m.starts_at) return null;
    const year = fmt(m.starts_at, m.timezone, { year: "numeric" });
    const sameYear = year === fmt(new Date().toISOString(), m.timezone, { year: "numeric" });
    const hour = (iso) => fmt(iso, m.timezone, { hour: "2-digit", minute: "2-digit" });
    const day = (iso) => fmt(iso, m.timezone, { day: "numeric", month: "long" });
    let time = hour(m.starts_at);
    if (m.ends_at) time += " às " + hour(m.ends_at) + (day(m.ends_at) !== day(m.starts_at) && new Date(m.ends_at) - new Date(m.starts_at) > 864e5 ? " de " + day(m.ends_at) : "");
    const here = (zone) => fmt(m.starts_at, zone, { day: "numeric", hour: "2-digit", minute: "2-digit" });
    if (here(m.timezone) !== here(undefined)) time += " (horário de " + m.timezone.split("/").pop().replaceAll("_", " ") + ")";
    return {
      number: fmt(m.starts_at, m.timezone, { day: "numeric" }),
      month: fmt(m.starts_at, m.timezone, { month: "short" }).replace(".", ""),
      long: fmt(m.starts_at, m.timezone, { weekday: "long", day: "numeric", month: "long" }) + (sameYear ? "" : " de " + year),
      time,
    };
  }
  const place = (m) => [m.venue_name, m.address].filter(Boolean).join(", ");
  function mapLink(m) {
    // Com endereço escrito, ele é mais útil à pessoa do que o ponto.
    const target = m.address ? place(m) : m.location ? m.location.latitude + "," + m.location.longitude : m.venue_name;
    return target ? "https://www.google.com/maps/search/?api=1&query=" + encodeURIComponent(target) : "";
  }
  function calendar(m) {
    const stamp = (iso) => new Date(iso).toISOString().replace(/[-:]|\.\d{3}/g, "");
    const safe = (v) => v.replace(/[\\;,]/g, "\\$&").replace(/\r?\n/g, "\\n");
    const title = m.main && invite.moments.length === 1 ? invite.title : invite.title + ": " + m.title;
    const lines = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Flow//Convite//PT", "BEGIN:VEVENT", "UID:" + m.id + "@flow", "DTSTAMP:" + stamp(invite.as_of), "DTSTART:" + stamp(m.starts_at), "DTEND:" + stamp(m.ends_at || new Date(new Date(m.starts_at).getTime() + 36e5).toISOString()), "SUMMARY:" + safe(title), place(m) && "LOCATION:" + safe(place(m)), "END:VEVENT", "END:VCALENDAR"].filter(Boolean);
    // O formato limita cada linha a 75 bytes, contando o espaço da continuação.
    const bytes = (v) => new TextEncoder().encode(v).length;
    const fold = (l) => { let out = "", row = ""; for (const c of l) { if (bytes(row + c) > 74) { out += row + "\r\n"; row = " "; } row += c; } return out + row; };
    const folded = lines.map(fold).join("\r\n") + "\r\n";
    const url = URL.createObjectURL(new Blob([folded], { type: "text/calendar;charset=utf-8" }));
    const a = h("a", { href: url, download: "convite.ics" });
    body.append(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 60000);
  }

  /* Estado */
  const saved = (g, m) => g.replies.find((r) => r.moment_id === m.id);
  const wants = (g, m) => picks.get(slot(g.id, m.id)) || saved(g, m)?.answer || "";
  function changes() {
    const guests = [];
    for (const g of invite.guests) {
      const answers = [];
      for (const m of invite.moments) {
        const old = saved(g, m), now = wants(g, m);
        if (now && (!old || old.answer !== now || old.reconfirm)) answers.push({ moment_id: m.id, answer: now });
      }
      const name = (renamed.get(g.id) ?? g.name).trim();
      if (answers.length || name !== g.name) guests.push({ id: g.id, ...(name !== g.name && { name }), answers });
    }
    const companions = extras.map((x) => ({ name: x.name.trim(), age_group: x.child ? "CHILD" : "ADULT", answers: invite.moments.filter((m) => x.answers[m.id]).map((m) => ({ moment_id: m.id, answer: x.answers[m.id] })) }));
    return { guests, companions };
  }
  const missing = () => invite.guests.reduce((n, g) => n + invite.moments.filter((m) => !wants(g, m)).length, 0);
  const missingText = () => (missing() === 1 ? "Falta " : "Faltam ") + plural(missing(), "resposta", "respostas");
  const mustConfirm = () => invite.guests.some((g) => g.replies.some((r) => r.reconfirm));
  function accept(next) {
    invite = next; picks = new Map(); renamed = new Map(); extras = []; attempt = null; message = ""; invalid = ""; loadedAt = Date.now();
  }

  /* Rede */
  async function api(path, options = {}) {
    const abort = new AbortController(), timer = setTimeout(() => abort.abort(), 15000);
    try {
      const r = await fetch("/v1/guest-invite" + path, { ...options, signal: abort.signal, cache: "no-store", credentials: "omit", referrerPolicy: "no-referrer", headers: { "Invite-Token": token, ...options.headers } });
      const data = await r.json().catch(() => null);
      if (r.ok && data) return { data };
      return { status: r.status, code: data?.error?.code || "" };
    } catch { return { status: 0, code: "offline" }; } finally { clearTimeout(timer); }
  }
  async function open() {
    token = decodeURIComponentSafe(location.hash.slice(1));
    if (!/^fi_[A-Za-z0-9_-]{64}$/.test(token)) return closed("Este link está incompleto", "Abra de novo pela mensagem que você recebeu ou peça outro link a quem convidou.");
    body.className = "wait";
    app.replaceChildren(h("p", { class: "state", role: "status" }, "Abrindo seu convite…"));
    const r = await api("");
    if (r.data) { accept(r.data); justSent = false; return render(); }
    if (r.status === 404 || r.status === 400) return closed("Este link não abre mais", "Ele pode ter sido trocado ou o convite removido. Peça outro link a quem convidou.");
    closed(r.status === 429 ? "Muita gente abrindo agora" : "Não deu para abrir o convite", r.status === 429 ? "Espere um minuto e tente de novo." : "Confira sua internet e tente de novo.", true);
  }
  function decodeURIComponentSafe(v) { try { return decodeURIComponent(v).trim(); } catch { return v; } }
  async function send() {
    if (sending) return;
    const out = changes();
    const nameless = extras.find((x) => !x.name.trim()) || invite.guests.find((g) => renamed.has(g.id) && !renamed.get(g.id).trim());
    if (nameless) { invalid = nameless.id; message = "Falta escrever um nome."; render(); document.getElementById("name-" + invalid)?.focus(); return; }
    const silent = extras.find((x) => !Object.keys(x.answers).length);
    if (silent) { message = "Escolha uma resposta para " + silent.name.trim() + "."; return bar(); }
    const payload = JSON.stringify(Object.fromEntries(Object.entries(out).filter(([, v]) => v.length)));
    // A mesma intenção repete a mesma chave: se a rede cair, nada é gravado duas vezes.
    if (!attempt || attempt.payload !== payload) attempt = { payload, key: uuid() };
    sending = true; message = ""; invalid = ""; bar();
    const r = await api("/replies", { method: "POST", body: payload, headers: { "Content-Type": "application/json", "Idempotency-Key": attempt.key } });
    sending = false;
    if (r.data) {
      accept(r.data); justSent = true; render();
      const done = document.getElementById("done"); done.focus({ preventScroll: true }); done.scrollIntoView({ block: "center" });
      return;
    }
    if (r.status && r.status !== 429 && r.status < 500) attempt = null;
    if (r.status === 404) return closed("Este link não abre mais", "Sua última resposta não foi salva. Peça outro link a quem convidou.");
    if (["reply_deadline_passed", "participation_transition", "party_seats_exceeded", "invalid_request"].includes(r.code)) {
      const fresh = await api("");
      if (fresh.data) accept(fresh.data);
      message = { reply_deadline_passed: "O prazo terminou antes do envio. Fale com quem convidou.", party_seats_exceeded: "Os lugares deste convite já foram preenchidos. Confira a lista." }[r.code] || "O convite mudou enquanto você respondia. Confira e envie de novo.";
      return render();
    }
    message = { capacity_full: "O evento está lotado e nada foi salvo. Escolha Talvez ou Não vou, ou fale com quem convidou.", rate_limited: "Muitas tentativas seguidas. Espere um minuto e envie de novo.", offline: "Sem conexão. Suas escolhas continuam aqui, tente de novo." }[r.code] || "Não deu para enviar agora. Suas escolhas continuam aqui, tente de novo.";
    bar();
  }
  function uuid() {
    if (crypto.randomUUID) return crypto.randomUUID();
    const b = crypto.getRandomValues(new Uint8Array(16)); b[6] = b[6] & 15 | 64; b[8] = b[8] & 63 | 128;
    return Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("").replace(/^(.{8})(.{4})(.{4})(.{4})/, "$1-$2-$3-$4-");
  }

  /* Telas */
  function closed(title, text, retry) {
    invite = null; body.className = "closed"; app.className = ""; app.removeAttribute("aria-busy"); document.title = title;
    app.replaceChildren(h("section", { class: "cover", role: "alert" }, h("h1", { class: "long" }, title), h("p", {}, text), retry && h("button", { class: "ghost", type: "button", onclick: open }, "Tentar de novo")));
    document.getElementById("bar")?.remove();
  }
  function choices(id, name, moment, value, onpick, locked, reconfirm) {
    const several = invite.moments.length > 1;
    return h("fieldset", { disabled: locked },
      h("legend", several ? {} : { class: "one" }, several ? moment.title : name + " vai?"),
      reconfirm && h("p", { class: "again" }, "Confirme de novo"),
      h("div", { class: "pick" }, ANSWERS.map(([code, label]) => h("label", { class: code },
        h("input", { type: "radio", name: "a-" + id + "-" + moment.id, value: code, checked: value === code, disabled: locked, "aria-label": label + ", " + name + ", " + moment.title, onchange: () => { onpick(code); justSent = false; message = ""; bar(); } }),
        h("span", {}, label)))));
  }
  function nameField(id, value, oninput) {
    const wrong = invalid === id;
    return [h("label", { class: "field" }, "Nome", h("input", { id: "name-" + id, type: "text", maxlength: 120, autocomplete: "off", autocapitalize: "words", value, "aria-invalid": wrong ? "true" : null, "aria-describedby": wrong ? "error-" + id : null, oninput: (e) => { oninput(e.target.value); message = ""; bar(); } })), wrong && h("p", { class: "error", id: "error-" + id }, "Escreva o nome.")];
  }
  function momentRow(m) {
    const w = when(m), map = mapLink(m);
    return h("li", { class: "moment" },
      w ? h("div", { class: "day", "aria-hidden": "true" }, h("b", {}, w.number), h("span", {}, w.month)) : h("div", { class: "day open", "aria-hidden": "true" }, h("b", {}, "?")),
      h("div", {},
        invite.moments.length > 1 && h("h3", {}, m.title),
        w ? [h("p", {}, h("strong", {}, w.long[0].toUpperCase() + w.long.slice(1))), h("p", {}, w.time)] : h("p", {}, h("strong", {}, "Data a definir")),
        place(m) ? h("p", {}, place(m)) : h("p", {}, "Local a definir"),
        h("div", { class: "links" }, map && h("a", { href: map, target: "_blank", rel: "noopener noreferrer" }, "Ver no mapa"), w && h("a", { href: "#", role: "button", onclick: (e) => { e.preventDefault(); calendar(m); } }, "Pôr na agenda"))));
  }
  function render() {
    // Cada evento fica sempre com a mesma das três cores do Flow.
    root.dataset.tone = parseInt(invite.experience_id.slice(-4), 16) % 3;
    document.querySelector("meta[name=theme-color]").content = getComputedStyle(root).getPropertyValue("--ground").trim();
    document.title = "Convite: " + invite.title;
    const cover = h("header", { class: "cover" },
      h("p", { class: "for" }, "Convite para " + invite.label),
      h("h1", { class: invite.title.length > 34 ? "long" : null }, invite.title),
      invite.host_name && h("p", { class: "host" }, "Quem convida: " + invite.host_name));
    app.removeAttribute("aria-busy");
    if (invite.status === "CANCELLED") {
      body.className = "closed"; app.className = "";
      cover.append(h("div", { class: "off", role: "alert" }, h("h2", {}, "Este evento foi cancelado"), h("p", {}, "Para saber mais, fale com quem convidou.")));
      app.replaceChildren(cover); document.getElementById("bar")?.remove();
      return;
    }
    body.className = ""; app.className = "two";
    const locked = !invite.can_reply, moments = invite.moments, people = invite.guests.length + extras.length;
    const late = invite.respond_by && new Date(invite.respond_by) <= new Date(invite.as_of);
    const answered = invite.guests.length && !missing() && !changes().guests.length;
    const setAll = (code) => {
      for (const g of invite.guests) for (const m of moments) picks.set(slot(g.id, m.id), code);
      for (const x of extras) for (const m of moments) x.answers[m.id] = code;
      justSent = false; message = ""; render();
    };
    const sheet = h("div", { class: "sheet" },
      justSent && h("section", { class: "done", id: "done", tabindex: "-1", role: "status" }, h("h2", {}, "Resposta enviada"), h("p", {}, missing() ? missingText().replace("Falta", "Ainda falta") + ". Você pode completar agora ou depois, por este mesmo link." : "Quem organiza já pode ver. Se algo mudar, abra este link de novo e altere.")),
      !locked && mustConfirm() && h("p", { class: "notice" }, h("strong", {}, "A data ou o local mudou."), "Confira abaixo e confirme as respostas de novo."),
      locked && h("p", { class: "notice" }, h("strong", {}, late ? "O prazo para responder terminou." : "As respostas estão encerradas."), "Se precisar mudar algo, fale com quem convidou."),
      h("section", {}, h("ul", {}, moments.map(momentRow))),
      invite.description && h("p", { class: "about" }, invite.description),
      h("section", { "aria-label": "Respostas" },
        h("h2", {}, locked || answered ? "Respostas" : people > 1 ? "Quem vai?" : "Você vai?"),
        !locked && invite.respond_by && h("p", { class: "sub" }, "Responda até " + fmt(invite.respond_by, moments[0]?.timezone, { weekday: "long", day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" }) + "."),
        !locked && people * moments.length > 2 && h("div", { class: "all" }, h("button", { class: "ghost", type: "button", onclick: () => setAll("GOING") }, people > 1 ? "Todos vão" : "Vou a tudo"), h("button", { class: "ghost", type: "button", onclick: () => setAll("DECLINED") }, people > 1 ? "Ninguém vai" : "Não vou a nada")),
        invite.guests.map((g) => h("div", { class: "person" },
          !locked && g.can_edit_name ? nameField(g.id, renamed.get(g.id) ?? g.name, (v) => renamed.set(g.id, v)) : h("h3", {}, g.name, g.age_group === "CHILD" && h("small", {}, "criança")),
          moments.map((m) => choices(g.id, g.name, m, wants(g, m), (v) => picks.set(slot(g.id, m.id), v), locked, !locked && saved(g, m)?.reconfirm)))),
        extras.map((x) => h("div", { class: "person" },
          nameField(x.id, x.name, (v) => { x.name = v; }),
          h("label", { class: "kid" }, h("input", { type: "checkbox", id: "kid-" + x.id, checked: x.child, onchange: (e) => { x.child = e.target.checked; } }), "É criança"),
          moments.map((m) => choices(x.id, x.name || "Acompanhante", m, x.answers[m.id], (v) => { x.answers[m.id] = v; }, false)),
          h("button", { class: "drop", type: "button", onclick: () => { extras = extras.filter((o) => o !== x); message = ""; render(); } }, "Não levar mais"))),
        !locked && invite.open_seats > extras.length && h("div", { class: "person" },
          h("p", {}, "Este convite tem mais " + plural(invite.open_seats - extras.length, "lugar", "lugares") + "."),
          h("div", { class: "all" }, h("button", { class: "ghost", type: "button", id: "add", onclick: () => {
            const x = { id: "x" + ++serial, name: "", child: false, answers: Object.fromEntries(moments.map((m) => [m.id, "GOING"])) };
            extras.push(x); justSent = false; render(); document.getElementById("name-" + x.id).focus();
          } }, "Adicionar acompanhante")))),
      h("p", { class: "foot" }, "Quem organiza vê os nomes e as respostas deste convite. Outros convidados não aparecem aqui, e quem tiver este link pode responder por " + (people > 1 ? "vocês" : "você") + ". Convite feito com ", h("b", {}, "Flow"), "."));
    app.replaceChildren(cover, sheet);
    bar();
  }
  function bar() {
    let el = document.getElementById("bar");
    const c = changes(), count = c.guests.length + c.companions.length;
    if (!invite.can_reply || (!count && !message)) { el?.remove(); return; }
    if (!el) { el = h("div", { class: "bar", id: "bar" }, h("div", {}, h("p", { role: "status" }), h("button", { class: "send", type: "button", onclick: send }))); body.append(el); }
    el.querySelector("p").textContent = message || (missing() ? missingText() : "");
    const button = el.querySelector("button");
    button.disabled = sending || !count;
    button.textContent = sending ? "Enviando…" : mustConfirm() ? "Confirmar" : "Enviar resposta";
  }

  addEventListener("hashchange", open);
  // Voltar à página depois de um tempo mostra a data e o local atuais, sem
  // descartar o que a pessoa ainda não enviou.
  document.addEventListener("visibilitychange", async () => {
    if (document.hidden || !invite || sending || Date.now() - loadedAt < 60000) return;
    const before = JSON.stringify(changes());
    if (before !== '{"guests":[],"companions":[]}' && !mustConfirm()) return;
    const r = await api("");
    if (r.data && invite && !sending && JSON.stringify(changes()) === before && !picks.size && !extras.length) { accept(r.data); render(); }
  });
  open();
}
